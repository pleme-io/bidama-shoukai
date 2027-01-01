@moduledoc """
shoukai/kubernetes — a source over a cluster's API: each entity of a model is one kind of object, and each of its columns is a path into that object. A source only reads; `doer` changes one object, for an action that is declared and switched on.

    id_of("default", "web.v2") #=> "default.web.v2"
"""

use("kyohi", [:raised])
use("retsu", %i[first flat_map is_empty size])
use("shisutemu", %i[status_of stderr_of stdout_of])
use("shoukai/toi", %i[asked columns question])

@doc """
id_of: one object's id: its namespace, a dot, its name. A namespace has no dot in it, so the first dot always parts the two.

    id_of("ns", "a.b") #=> "ns.a.b"
"""
def id_of(namespace, name)
  "#{namespace}.#{name}"
end

@doc """
parted: an id as its namespace and its name. Anything that could reach another path of the API is refused.

    parted("ns.a.b") #=> ["ns", "a.b"]
    raised(() -> parted("ns.a/../../secrets")) #=> :bad_request
"""
def parted(id)
  words = split(id, ".")
  plain = "abcdefghijklmnopqrstuvwxyz0123456789-."
  strange = filter((c) -> not contains?(plain, c), chars(id))
  if size(words) < 2 or
      first(words) == "" or
      words[1] == "" or
      not is_empty(strange)
    raise(:bad_request, "an id is a namespace, a dot and a name")
  end
  [first(words), join(drop(1, words), ".")]
end

@doc """
at: the value a path leads to inside an object, or nil where the path ends early.

    at({"a" => {"b" => 1}}, ["a", "b"]) #=> 1
    at({"a" => nil}, ["a", "b"]) #=> nil
"""
def at(object, path)
  if is_empty(path) or object.nil?
    object
  else
    at(get(object, first(path)), drop(1, path))
  end
end

@doc """
object_id: one object's id under its shape: a kind that is in no namespace goes by its name alone.
"""
def object_id(shape, object)
  name = at(object, %w[metadata name])
  if shape[:wide] == true
    name
  else
    id_of(at(object, %w[metadata namespace]), name)
  end
end

@doc """
place_of: where an id leads under its shape: the namespace, nil for a kind that is in none, and the name.

    place_of({wide: true}, "a.b") #=> [nil, "a.b"]
    place_of({}, "ns.a") #=> ["ns", "a"]
    raised(() -> place_of({wide: true}, "a/b")) #=> :bad_request
"""
def place_of(shape, id)
  if shape[:wide] == true
    [nil, parted("x.#{id}")[1]]
  else
    parted(id)
  end
end

def object_path(shape, place)
  if place[0].nil?
    "#{shape[:api]}/#{shape[:plural]}/#{place[1]}"
  else
    "#{shape[:api]}/namespaces/#{place[0]}/#{shape[:plural]}/#{place[1]}"
  end
end

def row_of(shape, names, object)
  reduce(
    fn(acc, c)
      name = first(c)
      if name == "id"
        assoc(acc, "id", object_id(shape, object))
      else
        path = get(shape[:columns], name)
        if path.nil?
          raise(:unmapped, "column #{name} has no path")
        end
        assoc(acc, name, at(object, path))
      end
    end,
    {},
    names
  )
end

def pages(read, path, next, acc)
  more = if next == ""
    ""
  else
    "&continue=#{next}"
  end
  page = read("#{path}?limit=500#{more}")
  got = append(acc, page["items"] or [])
  following = at(page, %w[metadata continue]) or ""
  if following == ""
    got
  else
    pages(read, path, following, got)
  end
end

def list_path(shape)
  if shape[:namespace].nil? or shape[:wide] == true
    "#{shape[:api]}/#{shape[:plural]}"
  else
    "#{shape[:api]}/namespaces/#{shape[:namespace]}/#{shape[:plural]}"
  end
end

def kept?(row, known)
  is_empty(
    filter(
      fn(e)
        a = first(e)
        if a == "limit"
          false
        elsif a == "before"
          not text_before?(row["id"], e[1])
        else
          to_s(get(row, a)) != e[1]
        end
      end,
      map_entries(known)
    )
  )
end

def outside?(shape, place)
  not place[0].nil? and
    not shape[:namespace].nil? and
    shape[:namespace] != place[0]
end

def text_before?(a, b)
  compare(a, b) < 0
end

@doc """
source: a cluster as a source. `shapes` says, for each entity, the `api` path, the `plural`, the one `namespace` it is kept to (nil for all), and `columns`: the path of every column but the id. `read` takes a path of the API and answers the object there, or nil when there is none.
"""
def source(model, shapes, read)
  source_by(model, shapes, read, (_entity, rows) -> rows())
end

@doc """
source_by: a source whose lists go through `kept`, which is given the entity and a function that asks the cluster for its rows, newest id first. `lately(ms, clock)[:kept]` answers many callers with one list.
"""
def source_by(model, shapes, read, kept)
  fn(q, known)
    shape = get(shapes, q[:entity])
    if shape.nil?
      raise(:unmapped, "#{to_s(q[:entity])} has no shape")
    end
    names = columns(model, q[:entity])
    if q[:verb] == :get
      place = place_of(shape, known["id"])
      if outside?(shape, place)
        []
      else
        found = read(object_path(shape, place))
        if found.nil?
          []
        else
          [row_of(shape, names, found)]
        end
      end
    else
      rows = kept(
        q[:entity],
        () -> listed(shape, names, pages(read, list_path(shape), "", []))
      )
      take(known["limit"], filter((r) -> kept?(r, known), rows))
    end
  end
end

def listed(shape, names, objects)
  rows = map((o) -> row_of(shape, names, o), objects)
  reverse(sort_keyed((r) -> r["id"], rows))
end

@doc """
lately: lists that are asked for again within `ms` are not made again: `{kept:, forget:}`. `kept` is for `source_by`; `forget` drops them all, for after a change. With 0 each list is made anew. `clock` answers in milliseconds.
"""
def lately(ms, clock)
  held = cell({})
  {
    kept: fn(entity, rows)
      now = clock()
      had = get(cell_get(held), entity)
      if had and now - had[:at] < ms
        had[:rows]
      else
        made = rows()
        cell_put(held, assoc(cell_get(held), entity, {at: clock(), rows: made}))
        made
      end
    end,
    forget: () -> cell_put(held, {})
  }
end

@doc """
kubectl: a `read` that asks through `kubectl get --raw`, with whatever login that command has. An object that is not there is nil, and any other failure raises.
"""
def kubectl(flags)
  fn(path)
    cap = exec_capture(
      *append(append(["kubectl"], flags), ["get", "--raw", path])
    )
    object_said(status_of(cap), stdout_of(cap), stderr_of(cap))
  end
end

def object_said(status, out, err)
  if status == 0
    json_read(out)
  elsif contains?(err, "(NotFound)")
    nil
  else
    raise(:unreachable, "the cluster did not answer")
  end
end

@doc """
doer: how a cluster does the actions of a model. `changes` holds, for each action by name, a function from the object as it is, the checked arguments and the caller's name to `{ops:, part:}`: a JSON patch, and the subresource it goes to or nil. It raises `:refused` when the object is not ready for it. An op `test` in the patch holds what was seen to what is there when it is written. `write` takes the kind, the namespace, the name and that change.
"""
def doer(shapes, changes, read, write)
  fn(deed, known, caller)
    shape = get(shapes, deed[:entity])
    change = get(changes, deed[:name])
    if shape.nil? or change.nil?
      raise(:refused, "the cluster has no way to do #{deed[:name]}")
    end
    place = placed_or_refused(shape, known["id"])
    if outside?(shape, place)
      raise(:not_found, "there is no such object")
    end
    found = begin
      read(object_path(shape, place))
    rescue _e
      raise(:refused, "the cluster did not answer, and nothing was changed")
    end
    if found.nil?
      raise(:not_found, "there is no such object")
    end
    write(kind_of(shape), place[0], place[1], change(found, known, caller))
  end
end

def placed_or_refused(shape, id)
  place_of(shape, id)
rescue e
  raise(:refused, e.message)
end

@doc """
kind_of: a shape's kind as `kubectl` names it in full: the plural, the version and the group.

    kind_of({api: "/apis/x.io/v1", plural: "templates"}) #=> "templates.v1.x.io"
"""
def kind_of(shape)
  words = split(shape[:api], "/")
  "#{shape[:plural]}.#{words[3]}.#{words[2]}"
end

@doc """
patch_words: a change as the words after `kubectl`.

    patch_words("k.v1.x.io", "a", "b", {ops: [], part: nil}) #=> ["patch", "k.v1.x.io/b", "--namespace=a", "--type=json", "--patch=[]"]
"""
def patch_words(kind, namespace, name, change)
  part = if change[:part].nil?
    []
  else
    ["--subresource=#{change[:part]}"]
  end
  append(
    ["patch", "#{kind}/#{name}", "--namespace=#{namespace}", "--type=json"],
    part,
    ["--patch=#{json_stringify(change[:ops])}"]
  )
end

@doc """
kubectl_patch: a `write` through `kubectl patch`, with whatever login that command has. An object that went away is `:not_found`; after any other failure it raises `:unreachable`, since the change may have been made.
"""
def kubectl_patch(flags)
  fn(kind, namespace, name, change)
    cap = exec_capture(
      *append(["kubectl"], flags, patch_words(kind, namespace, name, change))
    )
    change_said(status_of(cap), stderr_of(cap))
  end
end

def change_said(status, err)
  if status == 0
    :changed
  elsif contains?(err, "(NotFound)")
    raise(:not_found, "there is no such object")
  else
    raise(:unreachable, "the cluster did not say it was changed")
  end
end

@doc """
mounted: the file in which Kubernetes keeps the token of a pod.

    ends_with?(mounted, "/token") #=> true
"""
def mounted()
  "/var/run/secrets/kubernetes.io/serviceaccount/token"
end

@doc """
inside: how a pod asks the API of its own cluster, at `cluster`: `ask` takes a method, a path, the content type and the body, and answers status and body. The token is read from `token_file` again each time, since a cluster replaces it; the authority to trust is the one `BLUE_TLS_ROOTS` names. `wait_ms` bounds each call.
"""
def inside(cluster, token_file, wait_ms)
  fn(method, path, type, body)
    out = http_request(
      method,
      "#{cluster}#{path}",
      {
        "Authorization" => "Bearer #{trim(read_file(token_file))}",
        "Accept" => "application/json",
        "Content-Type" => type
      },
      body,
      wait_ms
    )
    [out[:status], out[:body]]
  end
end

@doc """
asking: a `read` over `ask`, as `inside` makes it. An object that is not there is nil, and any other answer than the object raises.
"""
def asking(ask)
  fn(path)
    out = ask("GET", path, "application/json", nil)
    if out[0] == 200
      json_read(out[1])
    elsif out[0] == 404
      nil
    else
      raise(:unreachable, "the cluster answered #{to_s(out[0])}")
    end
  end
end

@doc """
patching: a `write` over `ask`, as `inside` makes it: one JSON patch to one object. An object that is not there is `:not_found`, and one that is another now than what the patch holds is `:refused`; both changed nothing. After anything else nobody knows, which raises `:unreachable`.
"""
def patching(ask)
  fn(kind, namespace, name, change)
    words = split(kind, ".")
    part = if change[:part].nil?
      ""
    else
      "/#{change[:part]}"
    end
    out = ask(
      "PATCH",
      "/apis/#{join(drop(2, words), ".")}/#{words[1]}/namespaces/#{namespace}/#{words[0]}/#{name}#{part}",
      "application/json-patch+json",
      json_stringify(change[:ops])
    )
    if out[0] == 200
      :changed
    elsif out[0] == 404
      raise(:not_found, "there is no such object")
    elsif member?(out[0], [400, 403, 409, 422])
      raise(:refused, "the cluster refused it, and nothing was changed")
    else
      raise(:unreachable, "the cluster did not say it was changed")
    end
  end
end

def types()
  {"text" => :text, "timestamp" => :timestamp, "bool" => :bool, "int" => :int}
end

def field_in(entity, name, field)
  type = get(types, field["type"])
  if type.nil?
    raise(:bad_contract, "#{entity}.#{name} has a type nobody here knows")
  end
  {type:, null: true, one_of: field["one_of"] or [], says: field["says"] or ""}
end

def entity_in(name, e)
  fields = map_entries(e["fields"])
  if not e["fields"]["id"].nil?
    raise(:bad_contract, "#{name}.id is the id of the object")
  end
  {
    key: "id",
    many: e["many"],
    fields: reduce(
      (acc, f) -> assoc(acc, f[0], field_in(name, f[0], f[1])),
      {"id" => {type: :text, null: false}},
      fields
    ),
    indexes: map((f) -> [f[0]], filter((f) -> f[1]["filter"] == true, fields))
  }
end

@doc """
contract: what an operator's contract says, for the kinds that are named in `only`: `model` for a desk, `shapes` for a source, and `actions` as the contract has them. A contract is generated beside the operator's own types, so nothing of a kind is written here: its entities with their fields, paths and words, and its actions with what refuses them and the one patch they make. `namespace` keeps every kind that has one to it, nil for all.

    raised(() -> contract({"entities" => {}}, ["x"], nil)) #=> :bad_contract
"""
def contract(said, only, namespace)
  lost = filter((n) -> get(said["entities"], n).nil?, only)
  if not is_empty(lost)
    raise(:bad_contract, "the contract has no #{join(lost, ", ")}")
  end
  {
    model: {
      name: said["name"],
      version: said["version"],
      entities: reduce(
        (acc, n) -> assoc(acc, n, entity_in(n, get(said["entities"], n))),
        {},
        only
      )
    },
    shapes: reduce(
      (acc, n) -> assoc(acc, n, shape_in(get(said["entities"], n), namespace)),
      {},
      only
    ),
    actions: filter((a) -> member?(a["entity"], only), said["actions"] or [])
  }
end

def shape_in(e, namespace)
  {
    api: e["api"],
    plural: e["plural"],
    namespace:,
    wide: e["namespaced"] == false,
    columns: reduce(
      (acc, f) -> assoc(acc, f[0], f[1]["path"]),
      {},
      map_entries(e["fields"])
    )
  }
end

def declared_elsewhere?(object, labels)
  carried = at(object, %w[metadata labels]) or {}
  not is_empty(filter((l) -> not get(carried, l).nil?, labels)) or
    not is_empty(at(object, %w[metadata ownerReferences]) or [])
end

def holds?(when_, object, known, labels)
  if when_ == "declared_elsewhere"
    declared_elsewhere?(object, labels)
  else
    e = first(map_entries(when_))
    if e[0] == "absent"
      at(object, e[1]).nil?
    elsif e[0] == "is"
      at(object, e[1][0]) == e[1][1]
    elsif e[0] == "is_not"
      at(object, e[1][0]) != e[1][1]
    elsif e[0] == "differs_from_arg"
      at(object, e[1][0]) != get(known, e[1][1])
    else
      raise(:bad_contract, "nobody here knows what #{e[0]} means")
    end
  end
end

def pointer(path)
  join(map((p) -> "/#{replace(replace(p, "~", "~0"), "/", "~1")}", path), "")
end

@doc """
held_to: the tests a patch carries, so that it changes only what was looked at: each field that an argument had to equal.
"""
def held_to(action, object)
  flat_map(
    action["refuses"] or [],
    fn(r)
      path = if r["when"] == "declared_elsewhere"
        nil
      else
        first(r["when"]["differs_from_arg"] or [nil])
      end
      if path.nil?
        []
      else
        [{op: "test", path: pointer(path), value: at(object, path)}]
      end
    end
  )
end

def written(action, object, known, mark)
  e = first(map_entries(action["writes"]))
  if e[0] == "arg"
    {op: "add", path: pointer(e[1][0]), value: get(known, e[1][1])}
  elsif e[0] == "value"
    {op: "add", path: pointer(e[1][0]), value: e[1][1]}
  elsif e[0] == "mark" and at(object, %w[metadata annotations]).nil?
    {op: "add", path: "/metadata/annotations", value: {e[1] => mark}}
  elsif e[0] == "mark"
    {op: "add", path: pointer(["metadata", "annotations", e[1]]), value: mark}
  else
    raise(:bad_contract, "nobody here knows how to write #{e[0]}")
  end
end

@doc """
contract_changes: how a `doer` does each action of a contract: what refuses it is asked in order, and then it is one patch, held to what was looked at. `labels` are those of an object that something else keeps as a file, and `clock` makes the marks differ.
"""
def contract_changes(actions, labels, clock)
  reduce(
    fn(acc, a)
      change = fn(object, known, caller)
        no = first(
          filter((r) -> holds?(r["when"], object, known, labels), a["refuses"])
        )
        if not no.nil?
          raise(:refused, no["says"])
        end
        mark = "#{clock()} #{caller}"
        {
          ops: append(held_to(a, object), [written(a, object, known, mark)]),
          part: a["part"]
        }
      end
      assoc(acc, "#{a["entity"]}_#{a["name"]}", change)
    end,
    {},
    actions
  )
end

def model()
  {
    name: "cluster",
    version: 1,
    entities: {
      template: {
        key: :id,
        fields: {
          id: {type: :text, null: false},
          phase: {type: :text, null: true},
          paused: {type: :bool, null: true}
        },
        indexes: [[:phase]]
      }
    }
  }
end

def shapes(namespace)
  {
    template: {
      api: "/apis/x.io/v1",
      plural: "templates",
      namespace:,
      columns: {"phase" => %w[status phase], "paused" => %w[spec suspend]}
    }
  }
end

def object(namespace, name, phase)
  {
    "metadata" => {"namespace" => namespace, "name" => name},
    "status" => {"phase" => phase}
  }
end

def cluster(path)
  if path == "/apis/x.io/v1/templates?limit=500"
    {
      "metadata" => {"continue" => "c2"},
      "items" => [object("a", "one", "Ready"), object("b", "two", "Failed")]
    }
  elsif path == "/apis/x.io/v1/templates?limit=500&continue=c2"
    {"metadata" => {}, "items" => [object("a", "three.x", "Ready")]}
  elsif path == "/apis/x.io/v1/namespaces/a/templates/three.x"
    object("a", "three.x", "Ready")
  end
end

def ask(namespace, verb, given)
  q = question(model, :template, verb)
  s = source(model, shapes(namespace), cluster)
  s(q, asked(q, given))
end

test "a list reads every page, newest id first, and keeps to its filters and limit"
  ids = (given) -> map((r) -> r["id"], ask(nil, :list, given))
  assert ids({}) == %w[b.two a.three.x a.one]
  assert ids({"phase" => "Ready"}) == %w[a.three.x a.one]
  assert ids({"before" => "b.two", "limit" => 1}) == ["a.three.x"]
  assert ids({"phase" => "nope"}) == []
end

test "a list asked for again within its time is not made again, and a change drops it"
  asked = cell(0)
  now = cell(0)
  read = fn(_path)
    cell_put(asked, cell_get(asked) + 1)
    {"metadata" => {}, "items" => [object("a", "one", "Ready")]}
  end
  asked_twice = fn(ms, at)
    recent = lately(ms, () -> cell_get(now))
    ask = source_by(model, shapes(nil), read, recent[:kept])
    cell_put(asked, 0)
    cell_put(now, 0)
    once = () -> ask({entity: :template, verb: :list}, {"limit" => 5})
    first_rows = once()
    cell_put(now, at)
    assert once() == first_rows
    before = cell_get(asked)
    recent[:forget]()
    once()
    [before, cell_get(asked)]
  end
  assert asked_twice(2000, 1999) == [1, 2]
  assert asked_twice(2000, 2000) == [2, 3]
  assert asked_twice(0, 0) == [2, 3]
end

test "a list of many is ordered at once, not one by one"
  many = map((i) -> object("a", "item-#{i}", "Ready"), range(6000))
  read = (_path) -> {"metadata" => {}, "items" => many}
  rows = source(
    model,
    shapes(nil),
    read
  )({entity: :template, verb: :list}, {"limit" => 2})
  assert map((r) -> r["id"], rows) == %w[a.item-999 a.item-998]
end

test "one object is asked for by its own path, and one that is not there is no row"
  assert ask(nil, :get, {"id" => "a.three.x"}) ==
    [{"id" => "a.three.x", "phase" => "Ready", "paused" => nil}]
  assert ask(nil, :get, {"id" => "a.gone"}) == []
end

test "a source kept to one namespace answers for no other"
  assert ask("b", :get, {"id" => "a.three.x"}) == []
  assert list_path(shapes("b")[:template]) ==
    "/apis/x.io/v1/namespaces/b/templates"
end

test "an id cannot lead to another path of the API"
  map(
    (id) -> assert raised(() -> parted(id)) == :bad_request,
    ["a", "a.", ".a", "a.b/c", "a.b?x=1", "a.b%2f", "A.b", unlines(["a.b"])]
  )
end

test "a column with no path and an entity with no shape are refused, not left empty"
  q = question(model, :template, :list)
  bare = {template: {api: "/apis/x.io/v1", plural: "templates", columns: {}}}
  assert raised(() -> source(model, bare, cluster)(q, asked(q, {}))) ==
    :unmapped
  assert raised(() -> source(model, {}, cluster)(q, asked(q, {}))) == :unmapped
end

def pausing(object, _known, caller)
  if at(object, %w[status phase]) != "Ready"
    raise(:refused, "it is not ready")
  end
  {
    ops: [
      {op: "test", path: "/status/phase", value: "Ready"},
      {op: "add", path: "/spec/suspend", value: true},
      {op: "add", path: "/metadata/annotations/by", value: caller}
    ],
    part: nil
  }
end

def try_pause(namespace, id, read, changes?)
  d = {name: "template_pause", entity: :template}
  does = doer(
    shapes(namespace),
    changes or {"template_pause" => pausing},
    read,
    (kind, ns, name, change) -> [kind, ns, name, change[:ops][2][:value]]
  )
  does(d, {"id" => id}, "ana")
end

test "a change goes to the one object it is for, with what was seen held in it"
  assert try_pause(nil, "a.three.x", cluster) ==
    %w[templates.v1.x.io a three.x ana]
  words = patch_words("k", "a", "b", {ops: [], part: "status"})
  assert member?("--subresource=status", words)
end

test "a change that cannot be made is refused before anything is written"
  why = (f) -> raised(f)
  assert why(() -> try_pause(nil, "a.gone", cluster)) == :not_found
  assert why(() -> try_pause("b", "a.three.x", cluster)) == :not_found
  assert why(() -> try_pause(nil, "a.b/c", cluster)) == :refused
  assert why(() -> try_pause(nil, "a.x", (_p) -> raise(:net, "x"))) == :refused
  assert why(() -> try_pause(nil, "a.x", (_p) -> object("a", "x", "Failed"))) ==
    :refused
  assert why(() -> try_pause(nil, "a.three.x", cluster, {})) == :refused
end

test "a pod reads its cluster page by page, and tells no object from no answer"
  page = (n) -> json_stringify(cluster("/apis/x.io/v1/templates?limit=500#{n}"))
  pod = fn(method, path, type, body)
    assert [method, type, body] == ["GET", "application/json", nil]
    if path == "/apis/x.io/v1/templates?limit=500"
      [200, page("")]
    elsif path == "/apis/x.io/v1/templates?limit=500&continue=c2"
      [200, page("&continue=c2")]
    else
      [404, "{}"]
    end
  end
  q = question(model, :template, :list)
  s = source(model, shapes(nil), asking(pod))
  assert map((r) -> r["id"], s(q, asked(q, {}))) == %w[b.two a.three.x a.one]
  assert asking(pod)("/none").nil?
  map(
    fn(status)
      assert raised(() -> asking((_m, _p, _t, _b) -> [status, "{}"])("/x")) ==
        :unreachable
    end,
    [401, 403, 500, 301]
  )
end

test "a pod changes one object by one patch, and says when nothing was changed"
  seen = (m, p, t, b) -> raise(:seen, json_stringify([m, p, t, b]))
  change = {ops: [{op: "test", path: "/a", value: "b"}], part: "status"}
  said = begin
    patching(seen)("templates.v1.x.io", "a", "b.c", change)
  rescue e
    json_read(e.message)
  end
  assert said ==
    [
      "PATCH",
      "/apis/x.io/v1/namespaces/a/templates/b.c/status",
      "application/json-patch+json",
      "[{\"op\":\"test\",\"path\":\"/a\",\"value\":\"b\"}]"
    ]
  after = fn(status)
    answer = (_m, _p, _t, _b) -> [status, ""]
    raised(() -> patching(answer)("t.v1.x.io", "a", "b", {ops: [], part: nil}))
  end
  assert after(200).nil?
  assert after(404) == :not_found
  assert map(after, [400, 403, 409, 422]) == map((_s) -> :refused, range(0, 4))
  assert map(after, [500, 502, 401]) == map((_s) -> :unreachable, range(0, 3))
end

test "outside a cluster there is nothing to ask", {
  kind: :integration,
  allow: %i[filesystem network]
}
  ask = inside("https://127.0.0.1:1", mounted, 1000)
  assert not raised(() -> ask("GET", "/version", "application/json", nil)).nil?
end

test "what kubectl says is an object, no object, or no answer"
  gone = "Error from server (NotFound): templates \"x\" not found"
  assert object_said(0, "{\"a\": 1}", "") == {"a" => 1}
  assert object_said(1, "", gone).nil?
  assert raised(() -> object_said(1, "", "refused")) == :unreachable
  assert change_said(0, "") == :changed
  assert raised(() -> change_said(1, gone)) == :not_found
  assert raised(() -> change_said(1, "timeout")) == :unreachable
end

test "a write whose answer is lost is never told as not done", {
  kind: :integration,
  allow: %i[network process]
}
  write = kubectl_patch(%w[--kubeconfig /nonexistent])
  assert raised(() -> write("k.v1.x.io", "a", "b", {ops: [], part: nil})) !=
    :refused
end

test "a cluster that cannot be reached raises, and never answers empty", {
  kind: :integration,
  allow: %i[network process]
}
  read = kubectl(%w[--kubeconfig /nonexistent])
  assert raised(() -> read("/version")) != nil
end

test "kind_of"
  assert kind_of({api: "/apis/x.io/v1", plural: "templates"}) ==
    "templates.v1.x.io"
end

test "at"
  assert at({"a" => {"b" => 1}}, %w[a b]) == 1
end

test "id_of"
  assert id_of("ns", "a.b") == "ns.a.b"
end

def spoken()
  {
    "name" => "x",
    "version" => 1,
    "entities" => {
      "run" => {
        "api" => "/apis/x.io/v1",
        "plural" => "runs",
        "many" => "runs",
        "namespaced" => true,
        "fields" => {
          "phase" => {
            "type" => "text",
            "path" => %w[status phase],
            "one_of" => ["Ready"],
            "says" => "Where it stands.",
            "filter" => true
          },
          "tries" => {
            "type" => "int",
            "path" => %w[status tries],
            "filter" => false
          }
        }
      },
      "policy" => {
        "api" => "/apis/x.io/v1",
        "plural" => "policies",
        "many" => "policies",
        "namespaced" => false,
        "fields" => {
          "on" => {"type" => "bool", "path" => %w[spec on], "filter" => true}
        }
      }
    },
    "actions" => [
      {
        "name" => "approve",
        "entity" => "run",
        "refuses" => [
          {"when" => {"absent" => %w[status waits]}, "says" => "none waits"},
          {
            "when" => {"differs_from_arg" => [%w[status waits], "hash"]},
            "says" => "another waits"
          }
        ],
        "part" => "status",
        "writes" => {"arg" => [%w[status ok], "hash"]}
      },
      {
        "name" => "pause",
        "entity" => "run",
        "refuses" => [
          {"when" => "declared_elsewhere", "says" => "kept elsewhere"},
          {"when" => {"is" => [%w[spec off], true]}, "says" => "it is so"}
        ],
        "writes" => {"value" => [%w[spec off], true]}
      },
      {
        "name" => "resume",
        "entity" => "run",
        "refuses" => [
          {"when" => {"is_not" => [%w[spec off], true]}, "says" => "it is so"}
        ],
        "writes" => {"value" => [%w[spec off], false]}
      },
      {
        "name" => "retry",
        "entity" => "run",
        "refuses" => [],
        "writes" => {"mark" => "x.io/a~b"}
      }
    ]
  }
end

test "a contract is a model, its shapes and its actions, for the kinds that are named"
  c = contract(spoken, %w[run policy], "ns")
  run = c[:model][:entities]["run"]
  assert run[:fields]["phase"] ==
    {type: :text, null: true, one_of: ["Ready"], says: "Where it stands."}
  assert run[:fields]["id"] == {type: :text, null: false}
  assert run[:indexes] == [["phase"]]
  shape = c[:shapes]["run"]
  assert [shape[:namespace], shape[:wide], shape[:columns]["tries"]] ==
    ["ns", false, %w[status tries]]
  assert size(c[:actions]) == 4
  assert contract(spoken, ["policy"], nil)[:actions] == []
  odd = fn(type)
    {"entities" => {"a" => {"fields" => {"f" => {"type" => type}}}}}
  end
  assert raised(() -> contract(odd("money"), ["a"], nil)) == :bad_contract
  taken = {"entities" => {"a" => {"fields" => {"id" => {"type" => "text"}}}}}
  assert raised(() -> contract(taken, ["a"], nil)) == :bad_contract
end

test "a kind that is in no namespace is read by its name, and is not kept to one"
  c = contract(spoken, ["policy"], "ns")
  object = {"metadata" => {"name" => "all"}, "spec" => {"on" => true}}
  read = fn(path)
    if path == "/apis/x.io/v1/policies/all"
      object
    elsif path == "/apis/x.io/v1/policies?limit=500"
      {"items" => [object]}
    end
  end
  ask = source(c[:model], c[:shapes], read)
  row = {"id" => "all", "on" => true}
  assert ask(question(c[:model], "policy", :get), {"id" => "all"}) == [row]
  q = question(c[:model], "policy", :list)
  assert ask(q, asked(q, {})) == [row]
end

test "an action of a contract is refused in order, and is one patch held to what was seen"
  c = contract(spoken, ["run"], nil)
  how = contract_changes(c[:actions], ["kept-by"], () -> 7)
  does = (name, object, known) -> get(how, "run_#{name}")(object, known, "ana")
  why = fn(name, object, known)
    begin
      does(name, object, known)
      nil
    rescue e
      e.message
    end
  end
  waits = {"status" => {"waits" => "h1"}}
  assert why("approve", {}, {"hash" => "h1"}) == "none waits"
  assert why("approve", waits, {"hash" => "h0"}) == "another waits"
  assert does("approve", waits, {"hash" => "h1"}) ==
    {
      ops: [
        {op: "test", path: "/status/waits", value: "h1"},
        {op: "add", path: "/status/ok", value: "h1"}
      ],
      part: "status"
    }
  assert does("pause", {}, {})[:ops] ==
    [{op: "add", path: "/spec/off", value: true}]
  assert why("pause", {"spec" => {"off" => true}}, {}) == "it is so"
  assert why("resume", {}, {}) == "it is so"
  filed = {"metadata" => {"labels" => {"kept-by" => "x"}}}
  owned = {"metadata" => {"ownerReferences" => [{"kind" => "Y"}]}}
  assert [why("pause", filed, {}), why("pause", owned, {})] ==
    ["kept elsewhere", "kept elsewhere"]
  assert does("retry", {}, {})[:ops][0][:value] == {"x.io/a~b" => "7 ana"}
  marked = {"metadata" => {"annotations" => {"z" => "1"}}}
  assert does("retry", marked, {})[:ops] ==
    [{op: "add", path: "/metadata/annotations/x.io~1a~0b", value: "7 ana"}]
end

test "what a contract says and nobody here knows is refused, never skipped"
  with = fn(refuses, writes)
    a = {
      "name" => "a",
      "entity" => "run",
      "refuses" => refuses,
      "writes" => writes
    }
    raised(() -> contract_changes([a], [], () -> 1)["run_a"]({}, {}, "ana"))
  end
  odd = [{"when" => {"older_than" => ["x"]}, "says" => "no"}]
  assert with(odd, {"value" => [["spec"], true]}) == :bad_contract
  assert with([], {"remove" => ["spec"]}) == :bad_contract
end
