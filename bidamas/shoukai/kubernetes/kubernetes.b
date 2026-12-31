@moduledoc """
shoukai/kubernetes — a source over a cluster's API: each entity of a model is one kind of object, and each of its columns is a path into that object. A source only reads; `doer` changes one object, for an action that is declared and switched on.

    id_of("default", "web.v2") #=> "default.web.v2"
"""

use("junjo", [:sort])
use("kyohi", [:raised])
use("retsu", %i[first is_empty size])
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

def row_of(shape, names, object)
  reduce(
    fn(acc, c)
      name = first(c)
      if name == "id"
        assoc(
          acc,
          "id",
          id_of(
            at(object, %w[metadata namespace]),
            at(object, %w[metadata name])
          )
        )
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
  if shape[:namespace].nil?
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

def text_before?(a, b)
  a != b and first(sort([a, b])) == a
end

@doc """
source: a cluster as a source. `shapes` says, for each entity, the `api` path, the `plural`, the one `namespace` it is kept to (nil for all), and `columns`: the path of every column but the id. `read` takes a path of the API and answers the object there, or nil when there is none.
"""
def source(model, shapes, read)
  fn(q, known)
    shape = get(shapes, q[:entity])
    if shape.nil?
      raise(:unmapped, "#{to_s(q[:entity])} has no shape")
    end
    names = columns(model, q[:entity])
    if q[:verb] == :get
      place = parted(known["id"])
      if not shape[:namespace].nil? and shape[:namespace] != place[0]
        []
      else
        found = read(
          "#{shape[:api]}/namespaces/#{place[0]}/#{shape[:plural]}/#{place[1]}"
        )
        if found.nil?
          []
        else
          [row_of(shape, names, found)]
        end
      end
    else
      rows = map(
        (o) -> row_of(shape, names, o),
        pages(read, list_path(shape), "", [])
      )
      ids = reverse(
        sort(map((r) -> r["id"], filter((r) -> kept?(r, known), rows)))
      )
      by_id = reduce((acc, r) -> assoc(acc, r["id"], r), {}, rows)
      map((i) -> get(by_id, i), take(known["limit"], ids))
    end
  end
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
    place = parted_or_refused(known["id"])
    if not shape[:namespace].nil? and shape[:namespace] != place[0]
      raise(:not_found, "there is no such object")
    end
    found = begin
      read(
        "#{shape[:api]}/namespaces/#{place[0]}/#{shape[:plural]}/#{place[1]}"
      )
    rescue _e
      raise(:refused, "the cluster did not answer, and nothing was changed")
    end
    if found.nil?
      raise(:not_found, "there is no such object")
    end
    write(kind_of(shape), place[0], place[1], change(found, known, caller))
  end
end

def parted_or_refused(id)
  parted(id)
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
