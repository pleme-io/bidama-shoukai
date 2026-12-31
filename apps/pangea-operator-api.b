@moduledoc """
The operator's API: what a pangea-operator keeps about its templates, for whoever may ask, and the few things a named caller may tell it to do.

With no words it serves REST, GraphQL and MCP at `listen`. With words it answers
one question and ends: `template list --phase Failed`. The cluster is reached
through `kubectl`, with whatever login that has. An action nobody is named for
in `may` is on no surface. Unlock and destroy are not here: the operator reads
no request for the first, and the second stays with a person.
"""

use("eigyou/kyuuji")
use("jisho", [:merge])
use("kyohi", [:raised])
use("retsu", %i[first is_empty])
use("settei")
use("shoukai", %i[answer asked_line desk power told_now])
use("shoukai/kubernetes", %i[at doer kubectl kubectl_patch])

@doc """
settings: every setting and what it is when nobody says otherwise. `callers_file` holds a JSON object from each caller's name to their token, or to `{token, speaks_for}` for one that asks for people: it names each in `X-On-Behalf-Of`, and `speaks_for` lists whom it may name, by address or by domain with its `@`. `prefix` is the path everything but the probes is under, for a balancer that shares one host and sends the path on unchanged; anything outside it is not here. `may` names, for each action, who may do it, parted by commas; with nobody named the action is off. `declared_labels` are the labels of an object that something else keeps as a file.

    settings[:may][:approve] #=> ""
"""
def settings()
  {
    listen: "127.0.0.1:8480",
    prefix: "",
    token_file: "",
    callers_file: "",
    kubeconfig: "",
    cluster_wait_s: 15,
    namespace: "",
    declared_labels: "engenho.pleme.io/declared-by,kustomize.toolkit.fluxcd.io/name,helm.toolkit.fluxcd.io/name",
    may: {approve: "", retry: "", pause: "", resume: ""}
  }
end

def surfaces()
  %i[rest spec graphql mcp]
end

@doc """
model: what is kept about a template.

    model[:entities][:template][:key] #=> :id
"""
def model()
  {
    name: "pangea-operator",
    version: 1,
    entities: {
      template: {
        key: :id,
        fields: {
          id: {type: :text, null: false},
          workspace: {type: :text, null: true},
          phase: {type: :text, null: true},
          phase_since: {type: :timestamp, null: true},
          paused: {type: :bool, null: true},
          paused_by_operator: {type: :bool, null: true},
          protected: {type: :bool, null: true},
          pending_plan: {type: :text, null: true},
          approved_plan: {type: :text, null: true},
          failures: {type: :int, null: true},
          planned_at: {type: :timestamp, null: true},
          applied_at: {type: :timestamp, null: true}
        },
        indexes: [[:workspace], [:phase], [:paused]]
      }
    }
  }
end

def shapes(namespace)
  {
    template: {
      api: "/apis/pangea.pleme.io/v1alpha1",
      plural: "infrastructuretemplates",
      namespace: if namespace == ""
        nil
      else
        namespace
      end,
      columns: {
        "workspace" => %w[spec pangeaNamespace],
        "phase" => %w[status phase],
        "phase_since" => %w[status phaseEnteredAt],
        "paused" => %w[spec suspend],
        "paused_by_operator" => %w[status autoSuspended],
        "protected" => %w[spec destroyProtection],
        "pending_plan" => %w[status pendingPlanHash],
        "approved_plan" => %w[status approvedPlanHash],
        "failures" => %w[status failureCount],
        "planned_at" => %w[status lastPlannedAt],
        "applied_at" => %w[status lastAppliedAt]
      }
    }
  }
end

def named(text)
  filter((n) -> n != "", map(trim, split(text, ",")))
end

@doc """
actions: the actions a template takes, each with those who may do it.

    map((a) -> a[:name], actions(settings[:may])) #=> ["approve", "retry", "pause", "resume"]
"""
def actions(may)
  [
    {
      name: "approve",
      entity: :template,
      args: {
        "plan_hash" => "The hash of the plan that waits, as pending_plan shows it."
      },
      callers: named(may[:approve]),
      says: "Approve the one plan that waits and has this hash."
    },
    {
      name: "retry",
      entity: :template,
      callers: named(may[:retry]),
      says: "Ask the operator to look at a template again now."
    },
    {
      name: "pause",
      entity: :template,
      callers: named(may[:pause]),
      says: "Stop the operator from working on a template."
    },
    {
      name: "resume",
      entity: :template,
      callers: named(may[:resume]),
      says: "Let the operator work on a paused template again."
    }
  ]
end

def kept_elsewhere(object, labels)
  carried = at(object, %w[metadata labels]) or {}
  marks = filter((l) -> not get(carried, l).nil?, labels)
  not is_empty(marks) or
    not is_empty(at(object, %w[metadata ownerReferences]) or [])
end

def approving(object, known, _caller)
  waits = at(object, %w[status pendingPlanHash])
  if waits.nil?
    raise(:refused, "no plan waits for approval")
  end
  if waits != known["plan_hash"]
    raise(:refused, "another plan waits now; read it before you approve")
  end
  {
    ops: [
      {op: "test", path: "/status/pendingPlanHash", value: waits},
      {op: "add", path: "/status/approvedPlanHash", value: waits}
    ],
    part: "status"
  }
end

def retrying(clock)
  fn(object, _known, caller)
    if at(object, %w[spec suspend]) == true
      raise(:refused, "the template is paused; resume it first")
    end
    value = "#{clock()} #{caller}"
    key = "pangea.pleme.io/reconcile-requested"
    op = if at(object, %w[metadata annotations]).nil?
      {op: "add", path: "/metadata/annotations", value: {key => value}}
    else
      {
        op: "add",
        path: "/metadata/annotations/#{replace(key, "/", "~1")}",
        value:
      }
    end
    {ops: [op], part: nil}
  end
end

def suspending(wanted, labels)
  fn(object, _known, _caller)
    if kept_elsewhere(object, labels)
      raise(
        :refused,
        "this template is declared elsewhere, which would put it back; change the declaration"
      )
    end
    if at(object, %w[spec suspend]) == true == wanted
      raise(:refused, "it already is so")
    end
    {ops: [{op: "add", path: "/spec/suspend", value: wanted}], part: nil}
  end
end

def changes(labels, clock)
  {
    "template_approve" => approving,
    "template_retry" => retrying(clock),
    "template_pause" => suspending(true, labels),
    "template_resume" => suspending(false, labels)
  }
end

@doc """
powers: the actions that have someone who may do them, with those callers; nil when there are none.

    powers(settings, [], nil, nil, nil) #=> nil
"""
def powers(set, callers, read, write, clock)
  open = filter((a) -> not is_empty(a[:callers]), actions(set[:may]))
  power(
    model,
    open,
    map((a) -> "template_#{a[:name]}", open),
    callers,
    doer(
      shapes(set[:namespace]),
      changes(named(set[:declared_labels]), clock),
      read,
      write
    )
  )
end

def caller_of(name, said)
  if string?(said)
    {name:, token: said}
  else
    {name:, token: said["token"], speaks_for: said["speaks_for"] or []}
  end
end

def callers_in(path)
  if path == ""
    []
  else
    map(
      (e) -> caller_of(first(e), e[1]),
      map_entries(json_read(read_file(path)))
    )
  end
end

def templates(set, read)
  shoukai::kubernetes::source(model, shapes(set[:namespace]), read)
end

@doc """
door: everything the API answers, as one handler. `/readyz` asks for no token and says only whether the cluster answers.
"""
def door(set, token, callers, read, write, clock)
  inside = desk(
    model,
    templates(set, read),
    token,
    surfaces,
    nil,
    powers(set, told_now(callers), read, write, clock),
    callers
  )
  fn(req)
    if req[:path] == "/readyz"
      if ready(read)
        eigyou::kyuuji::text(200, "ready")
      else
        eigyou::kyuuji::text(503, "the cluster does not answer")
      end
    else
      below = under(set[:prefix], req[:path])
      if below.nil?
        eigyou::kyuuji::not_found(req)
      else
        begin
          inside(assoc(req, :path, below))
        rescue e
          write_stderr(unlines(["pangea-operator-api: #{to_s(e.kind)}"]))
          eigyou::kyuuji::json(500, {refused: "it could not be answered"})
        end
      end
    end
  end
end

@doc """
under: a path without the prefix it is under, or nil when it is not under it. A prefix ends where a segment ends.

    under("/operator", "/operator/api/v1/templates") #=> "/api/v1/templates"
    under("/operator", "/operators/mcp") #=> nil
    under("", "/mcp") #=> "/mcp"
"""
def under(prefix, path)
  if prefix == ""
    path
  elsif starts_with?(path, "#{prefix}/")
    join(drop(length(chars(prefix)), chars(path)), "")
  end
end

def ready(read)
  not read("/version").nil?
rescue _e
  false
end

def login(set)
  bound = "--request-timeout=#{to_s(set[:cluster_wait_s])}s"
  if set[:kubeconfig] == ""
    [bound]
  else
    [bound, "--kubeconfig=#{set[:kubeconfig]}"]
  end
end

def said(set, read, words)
  a = asked_line(model, words)
  json_stringify(answer(templates(set, read), a[:question], a[:given]))
end

def main()
  set = settei::read("pangea-operator-api", settings)
  read = kubectl(login(set))
  if is_empty(argv)
    eigyou::kyuuji::serve(
      set[:listen],
      "/healthz",
      door(
        set,
        () -> trim(read_file(set[:token_file])),
        () -> callers_in(set[:callers_file]),
        read,
        kubectl_patch(login(set)),
        () -> now_ms
      )
    )
  else
    write_stdout(unlines([said(set, read, argv)]))
  end
end

def held(name, spec, status, meta?)
  {
    "metadata" => merge({"namespace" => "ns", "name" => name}, meta or {}),
    "spec" => spec,
    "status" => status
  }
end

def cluster(path)
  base = "/apis/pangea.pleme.io/v1alpha1"
  one = "#{base}/namespaces/ns/infrastructuretemplates"
  waiting = held(
    "waits",
    {"pangeaNamespace" => "w"},
    {"phase" => "Planned", "pendingPlanHash" => "h1", "failureCount" => 0}
  )
  known = {
    "/version" => {"major" => "1"},
    "#{base}/infrastructuretemplates?limit=500" => {"items" => [waiting]},
    "#{one}/waits" => waiting,
    "#{one}/calm" => held("calm", {}, {"phase" => "Ready"}),
    "#{one}/paused" => held(
      "paused",
      {"suspend" => true},
      {},
      {"annotations" => {"a" => "b"}}
    ),
    "#{one}/filed" => held(
      "filed",
      {},
      {},
      {
        "labels" => {"engenho.pleme.io/declared-by" => "x"},
        "annotations" => {"a" => "b"}
      }
    ),
    "#{one}/owned" => held(
      "owned",
      {},
      {},
      {"ownerReferences" => [{"kind" => "WorkspaceCatalog"}]}
    )
  }
  get(known, path)
end

def everyone()
  merge(
    settings,
    {may: {approve: "ana", retry: "ana", pause: "ana", resume: "ana, bo"}}
  )
end

def people()
  [
    {name: "ana", token: "ana-0123456789abcdef0123456789"},
    {name: "bo", token: "bo-0123456789abcdef0123456789"}
  ]
end

def reading()
  "read-0123456789abcdef0123456789"
end

def told(set, who, method, path, body, write)
  h = door(set, reading, people, cluster, write, () -> 17)
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request(method, path, ""),
    [["Authorization", "Bearer #{who}"], %w[Content-Type application/json]]
  )
  h(assoc(req, :body, body))
end

def shown(kind, namespace, name, change)
  raise(:refused, json_stringify([kind, namespace, name, change]))
end

def tried(name, action, body)
  out = told(
    everyone,
    people[0][:token],
    "POST",
    "/api/v1/templates/ns.#{name}/#{action}",
    body,
    shown
  )
  json_read(out[:body])["refused"]
end

test "a template is told as the operator keeps it"
  out = told(settings, reading, "GET", "/api/v1/templates/ns.waits", "", nil)
  row = json_read(out[:body])
  assert row["pending_plan"] == "h1"
  assert row["phase"] == "Planned"
  assert row["paused"].nil?
end

test "approve writes only the hash that waits, and holds it to what is there"
  wrote = json_read(tried("waits", "approve", "{\"plan_hash\":\"h1\"}"))
  assert wrote[0] == "infrastructuretemplates.v1alpha1.pangea.pleme.io"
  assert wrote[3]["part"] == "status"
  assert wrote[3]["ops"] ==
    [
      {"op" => "test", "path" => "/status/pendingPlanHash", "value" => "h1"},
      {"op" => "add", "path" => "/status/approvedPlanHash", "value" => "h1"}
    ]
  assert contains?(
    tried("waits", "approve", "{\"plan_hash\":\"h0\"}"),
    "another plan"
  )
  assert contains?(
    tried("calm", "approve", "{\"plan_hash\":\"h1\"}"),
    "no plan"
  )
end

test "retry leaves a new mark with the caller's name, and not on a paused template"
  bare = json_read(tried("calm", "retry", ""))[3]["ops"][0]
  key = "pangea.pleme.io/reconcile-requested"
  assert bare["value"] == {key => "17 ana"}
  marked = json_read(tried("filed", "retry", ""))[3]["ops"][0]
  assert marked["path"] ==
    "/metadata/annotations/pangea.pleme.io~1reconcile-requested"
  assert marked["value"] == "17 ana"
  assert contains?(tried("paused", "retry", ""), "resume it first")
end

test "pause and resume are refused where they would not last"
  assert json_read(tried("calm", "pause", ""))[3]["ops"][0]["value"] == true
  assert json_read(tried("paused", "resume", ""))[3]["ops"][0]["value"] == false
  assert contains?(tried("filed", "pause", ""), "declared elsewhere")
  assert contains?(tried("owned", "pause", ""), "declared elsewhere")
  assert contains?(tried("paused", "pause", ""), "already")
  assert contains?(tried("calm", "resume", ""), "already")
end

test "with nobody named nothing can be changed, and one name opens one action"
  never = (_k, _n, _o, _c) -> raise(:refused, "written")
  path = "/api/v1/templates/ns.calm"
  post = fn(set, who, action)
    told(set, who, "POST", "#{path}/#{action}", "", never)[:status]
  end
  map(
    fn(a)
      assert member?(post(settings, people[0][:token], a), [401, 404, 405])
    end,
    %w[approve retry pause resume unlock destroy]
  )
  only = merge(settings, {may: merge(settings[:may], {retry: "ana"})})
  assert post(only, people[0][:token], "retry") == 409
  assert member?(post(only, people[0][:token], "pause"), [404, 405])
  assert post(only, people[1][:token], "retry") == 403
  assert post(only, reading, "retry") == 403
end

test "a name in may without a token stops the start"
  lost = merge(settings, {may: merge(settings[:may], {retry: "eve"})})
  assert raised(() -> powers(lost, people, cluster, nil, nil)) ==
    :bad_credential
end

test "behind a prefix only what is under it answers, the probes aside"
  set = merge(settings, {prefix: "/operator"})
  status = (path) -> told(set, reading, "GET", path, "", nil)[:status]
  assert status("/operator/api/v1/templates/ns.waits") == 200
  map(
    (p) -> assert status(p) == 404,
    %w[/api/v1/templates/ns.waits /operator /operatorx/mcp /]
  )
  assert status("/readyz") == 200
end

test "an answer never holds the operator's own words about a failure"
  assert not contains?(json_stringify(model), "error")
  broken = door(
    settings,
    reading,
    [],
    (_p) -> raise(:net, "arn:aws:iam::1:role/x"),
    nil,
    nil
  )
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request("GET", "/api/v1/templates", ""),
    [["Authorization", "Bearer #{reading}"]]
  )
  out = broken(req)
  assert out[:status] == 503
  assert not contains?(out[:body], "arn")
  assert broken(merge(req, {path: "/graphql", query: 5}))[:status] == 500
end

test "callers are read from one file", {
  kind: :integration,
  allow: [:filesystem]
}
  file = path_join(temp_dir("callers"), "callers.json")
  write_file(file, "{\"ana\": \"t\"}")
  assert callers_in(file) == [{name: "ana", token: "t"}]
  assert callers_in("") == []
  assert caller_of("agent", {"token" => "t", "speaks_for" => ["@x.io"]}) ==
    {name: "agent", token: "t", speaks_for: ["@x.io"]}
  assert caller_of("agent", {"token" => "t"})[:speaks_for] == []
end

test "the door says ready only with a cluster"
  status = fn(read)
    h = door(settings, reading, [], read, nil, nil)
    h(eigyou::kyuuji::request("GET", "/readyz", ""))[:status]
  end
  assert status(cluster) == 200
  assert status((_p) -> raise(:net, "away")) == 503
end

test "the login and the one namespace are taken from the settings"
  assert login(settings) == ["--request-timeout=15s"]
  assert login(merge(settings, {kubeconfig: "/k"})) ==
    %w[--request-timeout=15s --kubeconfig=/k]
  assert shapes("ns")[:template][:namespace] == "ns"
  other = merge(settings, {namespace: "elsewhere"})
  path = "/api/v1/templates/ns.waits"
  assert told(other, reading, "GET", path, "", nil)[:status] == 404
end

test "a question on the command line is answered as JSON, and nothing can be done there"
  line = said(settings, cluster, %w[template get --id ns.waits])
  assert json_read(line)["pending_plan"] == "h1"
  assert raised(
    () -> said(everyone, cluster, %w[template retry --id ns.calm])
  ) == :usage
end
