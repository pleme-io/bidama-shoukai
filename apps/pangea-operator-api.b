@moduledoc """
The API of an operator, served from its contract: whatever its kinds keep, for whoever may ask, and the few things a named caller may tell it to do.

No kind, field or action is written here. They are in the contract, which the
operator generates from its own types, so a new one there is on every surface.
With no words it serves REST, GraphQL and MCP at `listen`. With words it answers
one question and ends: `infrastructure_template list --phase Failed`, or writes
the OpenAPI document: `openapi`. The cluster is reached with the login every pod
has, or with `through: "kubectl"` as whoever runs it. An action nobody is named
for in `may` is on no surface.
"""

use("eigyou/kyuuji")
use("jisho", [:merge])
use("kyohi", [:raised])
use("retsu", %i[first is_empty size])
use("settei")
use("shoukai", %i[answer asked_line desk openapi power told_now])

use(
  "shoukai/kubernetes",
  %i[
    asking
    contract
    contract_changes
    doer
    inside
    kubectl
    kubectl_patch
    lately
    mounted
    patching
    source_by
  ]
)

use("shoukai/sashizu", [:deeds])

@doc """
settings: every setting and what it is when nobody says otherwise. `callers_file` holds a JSON object from each caller's name to their token, or to `{token, speaks_for}` for one that asks for people: it names each in `X-On-Behalf-Of`, and `speaks_for` lists whom it may name, by address or by domain with its `@`. `prefix` is the path everything but the probes is under, for a balancer that shares one host and sends the path on unchanged; anything outside it is not here. `contract` is the file the operator generated, and `serves` the kinds of it that are served, parted by commas; empty for all. `may` names, for each action, who may do it: `approve=ana,bo;retry=ana`; an action that is not named is off. `most_asked` is how many questions one GraphQL request may hold; each is a walk through the cluster. `list_fresh_ms` is how long a list answers everybody who asks, before the cluster is asked again; an action makes the next one new, and 0 asks each time. `max_request` is the largest request in bytes, and `slowest` the bytes a second under which a caller is left. `cluster` is where a pod finds the API of its cluster. `declared_labels` are the labels of an object that something else keeps as a file.

    settings[:may] #=> ""
"""
def settings()
  {
    contract: "/etc/operator-api/contract.json",
    serves: "",
    listen: "127.0.0.1:8480",
    prefix: "",
    token_file: "",
    callers_file: "",
    through: "pod",
    cluster: "https://kubernetes.default.svc",
    pod_token_file: mounted,
    kubeconfig: "",
    cluster_wait_s: 15,
    most_asked: 3,
    max_request: 262_144,
    slowest: 8192,
    list_fresh_ms: 2000,
    namespace: "",
    declared_labels: "engenho.pleme.io/declared-by,kustomize.toolkit.fluxcd.io/name,helm.toolkit.fluxcd.io/name",
    may: ""
  }
end

@doc """
surfaces: Every way this service can be asked.
"""
def surfaces()
  %i[rest spec graphql mcp]
end

@doc """
named: The names in a list with commas.
"""
def named(text)
  filter((n) -> n != "", map(trim, split(text, ",")))
end

@doc """
allowed: who may do each action, by its name, as `may` says it: `approve=ana,bo;retry=ana`. An action that is not named there is off.

    allowed("approve=ana, bo;retry=ana") #=> {"approve" => ["ana", "bo"], "retry" => ["ana"]}
    allowed("") #=> {}
    raised(() -> allowed("approve")) #=> :bad_settings
"""
def allowed(text)
  reduce(
    fn(acc, part)
      words = map(trim, split(part, "="))
      if size(words) != 2 or words[0] == "" or is_empty(named(words[1]))
        raise(:bad_settings, "may is action=name,name;action=name")
      end
      assoc(acc, words[0], named(words[1]))
    end,
    {},
    filter((p) -> trim(p) != "", split(text, ";"))
  )
end

@doc """
acted: An action with who may do it.
"""
def acted(action, who)
  {
    name: action["name"],
    entity: action["entity"],
    args: action["args"] or {},
    callers: who,
    says: action["says"]
  }
end

@doc """
powers: the actions of the contract that have someone who may do them, with those callers; nil when there are none. A name in `may` that is no action stops the start.
"""
def powers(set, said, callers, read, write, clock)
  may = allowed(set[:may])
  names = map((a) -> a["name"], said[:actions])
  strange = filter((n) -> not member?(n, names), map(first, map_entries(may)))
  if not is_empty(strange)
    raise(:bad_settings, "there is no action #{join(strange, ", ")}")
  end
  open = filter((a) -> not get(may, a["name"]).nil?, said[:actions])
  power(
    said[:model],
    map((a) -> acted(a, get(may, a["name"])), open),
    map((a) -> "#{a["entity"]}_#{a["name"]}", open),
    callers,
    doer(
      said[:shapes],
      contract_changes(open, named(set[:declared_labels]), clock),
      read,
      write
    )
  )
end

@doc """
spoken: the contract at `contract`, for the kinds in `serves`, or for every kind when that is empty. Kept to one namespace, those are the kinds that live in one.
"""
def spoken(set)
  said_in(set, json_read(read_file(set[:contract])))
end

@doc """
said_in: The contract this service serves under these settings.
"""
def said_in(set, text)
  kinds = named(set[:serves])
  every = map(
    first,
    filter(
      (e) -> set[:namespace] == "" or e[1]["namespaced"] == true,
      map_entries(text["entities"])
    )
  )
  contract(
    text,
    if is_empty(kinds)
      every
    else
      kinds
    end,
    if set[:namespace] == ""
      nil
    else
      set[:namespace]
    end
  )
end

@doc """
caller_of: A caller with the token and whom it speaks for.
"""
def caller_of(name, said)
  if string?(said)
    {name:, token: said}
  else
    {name:, token: said["token"], speaks_for: said["speaks_for"] or []}
  end
end

@doc """
callers_in: The callers a file names.
"""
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

@doc """
door: everything the API answers, as one handler. `/readyz` asks for no token and says only whether the cluster answers.
"""
def door(set, said, token, callers, read, write, clock)
  recent = lately(set[:list_fresh_ms], () -> now_ms)
  inside = desk(
    said[:model],
    source_by(said[:model], said[:shapes], read, recent[:kept]),
    token,
    surfaces,
    nil,
    powers(
      set,
      said,
      told_now(callers),
      read,
      dropping(write, recent[:forget]),
      clock
    ),
    callers,
    set[:most_asked]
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
dropping: A write that first forgets what was kept.
"""
def dropping(write, forget)
  fn(kind, namespace, name, change)
    forget()
    write(kind, namespace, name, change)
  end
end

@doc """
under: a path without the prefix it is under, or nil when it is not under it. A prefix ends where a segment ends.

    under("/operator", "/operator/mcp") #=> "/mcp"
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

@doc """
ready: Whether the cluster answers.
"""
def ready(read)
  not read("/version").nil?
rescue _e
  false
end

@doc """
login: How kubectl reaches the cluster.
"""
def login(set)
  bound = "--request-timeout=#{to_s(set[:cluster_wait_s])}s"
  if set[:kubeconfig] == ""
    [bound]
  else
    [bound, "--kubeconfig=#{set[:kubeconfig]}"]
  end
end

@doc """
line: The answer to one question on the command line.
"""
def line(said, read, words)
  a = asked_line(said[:model], words)
  ask = shoukai::kubernetes::source(said[:model], said[:shapes], read)
  json_stringify(answer(ask, a[:question], a[:given]))
end

@doc """
listening: how the server listens: the largest request, and the bytes a second under which a caller is left.

    listening({max_request: 10, slowest: 5}) #=> {max_request: 10, slowest: 5}
"""
def listening(set)
  {max_request: set[:max_request], slowest: set[:slowest]}
end

@doc """
ways: how the cluster is read and written, as `through` says.

    raised(() -> ways({through: "x"})) #=> :bad_settings
"""
def ways(set)
  if set[:through] == "pod"
    ask = inside(
      set[:cluster],
      set[:pod_token_file],
      set[:cluster_wait_s] * 1000
    )
    {read: asking(ask), write: patching(ask)}
  elsif set[:through] == "kubectl"
    {read: kubectl(login(set)), write: kubectl_patch(login(set))}
  else
    raise(:bad_settings, "through is pod or kubectl")
  end
end

@doc """
document: the OpenAPI document of the contract with every action in it, whoever may do it: what clients are generated from.
"""
def document(said, prefix)
  every = map((a) -> acted(a, ["somebody"]), said[:actions])
  names = map((a) -> "#{a["entity"]}_#{a["name"]}", said[:actions])
  all = {deeds: deeds(said[:model], every, names), callers: [], does: nil}
  openapi(said[:model], "#{prefix}/api/v1", all)
end

@doc """
main: Serves the API, prints its description, or answers one question.
"""
def main()
  set = settei::read("pangea-operator-api", settings)
  said = spoken(set)
  if argv == ["openapi"]
    write_stdout(unlines([json_stringify(document(said, set[:prefix]))]))
  elsif is_empty(argv)
    reach = ways(set)
    eigyou::kyuuji::serve_metered(
      set[:listen],
      "/healthz",
      door(
        set,
        said,
        () -> trim(read_file(set[:token_file])),
        () -> callers_in(set[:callers_file]),
        reach[:read],
        reach[:write],
        () -> now_ms
      ),
      "pangea-operator-api",
      listening(set)
    )
  else
    write_stdout(unlines([line(said, ways(set)[:read], argv)]))
  end
end

@doc """
sample: A small contract for the tests.
"""
def sample()
  {
    "name" => "pangea-operator",
    "version" => 1,
    "entities" => {
      "infrastructure_template" => {
        "says" => "",
        "api" => "/apis/pangea.pleme.io/v1alpha1",
        "plural" => "infrastructuretemplates",
        "namespaced" => true,
        "many" => "infrastructure_templates",
        "fields" => {
          "phase" => {
            "type" => "text",
            "path" => %w[status phase],
            "says" => "Current phase of the template lifecycle.",
            "one_of" => %w[Ready Failed Planned],
            "filter" => true
          },
          "suspend" => {
            "type" => "bool",
            "path" => %w[spec suspend],
            "says" => "Suspend reconciliation for this template",
            "filter" => true
          },
          "pending_plan_hash" => {
            "type" => "text",
            "path" => %w[status pendingPlanHash],
            "says" => "Hash of the pending plan awaiting approv",
            "filter" => false
          },
          "failure_count" => {
            "type" => "int",
            "path" => %w[status failureCount],
            "says" => "Number of consecutive failures.",
            "filter" => false
          },
          "last_applied_at" => {
            "type" => "timestamp",
            "path" => %w[status lastAppliedAt],
            "says" => "Timestamp of the last successful apply.",
            "filter" => false
          },
          "pangea_namespace" => {
            "type" => "text",
            "path" => %w[spec pangeaNamespace],
            "says" => "Pangea namespace for state isolation.",
            "filter" => true
          }
        }
      },
      "operator_policy" => {
        "says" => "",
        "api" => "/apis/pangea.pleme.io/v1alpha1",
        "plural" => "operatorpolicies",
        "namespaced" => false,
        "many" => "operator_policies",
        "fields" => {
          "global_suspend" => {
            "type" => "bool",
            "path" => %w[spec globalSuspend],
            "filter" => true
          }
        }
      }
    },
    "actions" => [
      {
        "name" => "approve",
        "entity" => "infrastructure_template",
        "says" => "Approve the one plan that waits and has this hash.",
        "args" => {
          "plan_hash" => "The hash of the plan that waits, as pending_plan_hash shows it."
        },
        "refuses" => [
          {
            "when" => {"absent" => %w[status pendingPlanHash]},
            "says" => "no plan waits for approval"
          },
          {
            "when" => {
              "differs_from_arg" => [%w[status pendingPlanHash], "plan_hash"]
            },
            "says" => "another plan waits now; read it before you approve"
          }
        ],
        "part" => "status",
        "writes" => {"arg" => [%w[status approvedPlanHash], "plan_hash"]}
      },
      {
        "name" => "retry",
        "entity" => "infrastructure_template",
        "says" => "Ask the operator to look at a template again now.",
        "args" => {},
        "refuses" => [
          {
            "when" => {"is" => [%w[spec suspend], true]},
            "says" => "the template is paused; resume it first"
          }
        ],
        "writes" => {"mark" => "pangea.pleme.io/reconcile-requested"}
      },
      {
        "name" => "pause",
        "entity" => "infrastructure_template",
        "says" => "Stop the operator from working on a template.",
        "args" => {},
        "refuses" => [
          {
            "when" => "declared_elsewhere",
            "says" => "this template is declared elsewhere, which would put it back; change the declaration"
          },
          {
            "when" => {"is" => [%w[spec suspend], true]},
            "says" => "it already is so"
          }
        ],
        "writes" => {"value" => [%w[spec suspend], true]}
      },
      {
        "name" => "resume",
        "entity" => "infrastructure_template",
        "says" => "Let the operator work on a paused template again.",
        "args" => {},
        "refuses" => [
          {
            "when" => "declared_elsewhere",
            "says" => "this template is declared elsewhere, which would put it back; change the declaration"
          },
          {
            "when" => {"is_not" => [%w[spec suspend], true]},
            "says" => "it already is so"
          }
        ],
        "writes" => {"value" => [%w[spec suspend], false]}
      }
    ]
  }
end

@doc """
spoke: The sample under these settings.
"""
def spoke(set)
  said_in(set, sample)
end

@doc """
held: An object as the cluster holds it.
"""
def held(name, spec, status, meta?)
  {
    "metadata" => merge({"namespace" => "ns", "name" => name}, meta or {}),
    "spec" => spec,
    "status" => status
  }
end

@doc """
cluster: A cluster that answers from memory.
"""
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
    "#{base}/operatorpolicies/all" => {
      "metadata" => {"name" => "all"},
      "spec" => {"globalSuspend" => false}
    },
    "#{base}/operatorpolicies?limit=500" => {"items" => []},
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

@doc """
everyone: Settings under which people may act.
"""
def everyone()
  merge(settings, {may: "approve=ana;retry=ana;pause=ana;resume=ana, bo"})
end

@doc """
people: The callers of the tests.
"""
def people()
  [
    {name: "ana", token: "ana-0123456789abcdef0123456789"},
    {name: "bo", token: "bo-0123456789abcdef0123456789"}
  ]
end

@doc """
reading: The token that may only read.
"""
def reading()
  "read-0123456789abcdef0123456789"
end

@doc """
told: The service's answer to one request.
"""
def told(set, who, method, path, body, write)
  h = door(set, spoke(set), reading, people, cluster, write, () -> 17)
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request(method, path, ""),
    [["Authorization", "Bearer #{who}"], %w[Content-Type application/json]]
  )
  h(assoc(req, :body, body))
end

@doc """
shown: A write that raises with what it was asked to do.
"""
def shown(kind, namespace, name, change)
  raise(:refused, json_stringify([kind, namespace, name, change]))
end

@doc """
tried: Why an action on an object was refused.
"""
def tried(name, action, body)
  out = told(
    everyone,
    people[0][:token],
    "POST",
    "/api/v1/infrastructure_templates/ns.#{name}/#{action}",
    body,
    shown
  )
  json_read(out[:body])["refused"]
end

test "a template is told as the operator keeps it"
  out = told(
    settings,
    reading,
    "GET",
    "/api/v1/infrastructure_templates/ns.waits",
    "",
    nil
  )
  row = json_read(out[:body])
  assert row["pending_plan_hash"] == "h1"
  assert row["phase"] == "Planned"
  assert row["suspend"].nil?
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
  path = "/api/v1/infrastructure_templates/ns.calm"
  post = fn(set, who, action)
    told(set, who, "POST", "#{path}/#{action}", "", never)[:status]
  end
  map(
    fn(a)
      assert member?(post(settings, people[0][:token], a), [401, 404, 405])
    end,
    %w[approve retry pause resume unlock destroy]
  )
  only = merge(settings, {may: "retry=ana"})
  assert post(only, people[0][:token], "retry") == 409
  assert member?(post(only, people[0][:token], "pause"), [404, 405])
  assert post(only, people[1][:token], "retry") == 403
  assert post(only, reading, "retry") == 403
end

test "a name in may without a token stops the start"
  lost = merge(settings, {may: "retry=eve"})
  assert raised(() -> powers(lost, spoke(lost), people, cluster, nil, nil)) ==
    :bad_credential
end

test "behind a prefix only what is under it answers, the probes aside"
  set = merge(settings, {prefix: "/operator"})
  status = (path) -> told(set, reading, "GET", path, "", nil)[:status]
  assert status("/operator/api/v1/infrastructure_templates/ns.waits") == 200
  map(
    (p) -> assert status(p) == 404,
    %w[/api/v1/infrastructure_templates/ns.waits /operator /operatorx/mcp /]
  )
  assert status("/readyz") == 200
end

test "an answer never holds the operator's own words about a failure"
  broken = door(
    settings,
    spoke(settings),
    reading,
    [],
    (_p) -> raise(:net, "arn:aws:iam::1:role/x"),
    nil,
    nil
  )
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request("GET", "/api/v1/infrastructure_templates", ""),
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
    h = door(settings, spoke(settings), reading, [], read, nil, nil)
    h(eigyou::kyuuji::request("GET", "/readyz", ""))[:status]
  end
  assert status(cluster) == 200
  assert status((_p) -> raise(:net, "away")) == 503
end

test "the login and the one namespace are taken from the settings"
  assert procedure?(ways(settings)[:write])
  assert procedure?(ways(merge(settings, {through: "kubectl"}))[:read])
  assert login(settings) == ["--request-timeout=15s"]
  assert login(merge(settings, {kubeconfig: "/k"})) ==
    %w[--request-timeout=15s --kubeconfig=/k]
  other = merge(settings, {namespace: "elsewhere"})
  path = "/api/v1/infrastructure_templates/ns.waits"
  assert told(other, reading, "GET", path, "", nil)[:status] == 404
end

test "a question on the command line is answered as JSON, and nothing can be done there"
  said = line(
    spoke(settings),
    cluster,
    %w[infrastructure_template get --id ns.waits]
  )
  assert json_read(said)["pending_plan_hash"] == "h1"
  assert raised(
    fn()
      line(
        spoke(everyone),
        cluster,
        %w[infrastructure_template retry --id ns.calm]
      )
    end
  ) == :usage
end

test "every kind of the contract is served, one that is in no namespace by its name alone"
  ask = fn(set, path)
    out = told(set, reading, "GET", "/api/v1/#{path}", "", nil)
    [out[:status], json_read(out[:body])]
  end
  assert ask(settings, "operator_policies/all") ==
    [200, {"id" => "all", "global_suspend" => false}]
  assert ask(settings, "operator_policies") == [200, []]
  kept = merge(settings, {namespace: "ns"})
  assert map(first, map_entries(spoke(kept)[:shapes])) ==
    ["infrastructure_template"]
  only = merge(settings, {serves: "infrastructure_template"})
  assert get(
    told(only, reading, "GET", "/api/v1/operator_policies", "", nil),
    :status
  ) == 404
  assert raised(() -> spoke(merge(settings, {serves: "x"}))) == :bad_contract
end

test "the document has every kind with its words and every action, and no id twice"
  doc = json_read(json_stringify(document(spoke(settings), "/operator")))
  paths = map(first, map_entries(doc["paths"]))
  assert member?(
    "/operator/api/v1/infrastructure_templates/{id}/approve",
    paths
  )
  assert member?("/operator/api/v1/operator_policies/{id}", paths)
  phase = get(
    doc["components"]["schemas"]["InfrastructureTemplate"]["properties"],
    "phase"
  )
  assert contains?(json_stringify(phase), "\"Planned\"")
end

test "may names only actions of the contract"
  odd = merge(settings, {may: "destroy=ana"})
  assert raised(() -> powers(odd, spoke(odd), people, nil, nil, nil)) ==
    :bad_settings
end

test "a tool takes the words and the truth values its schema names"
  ask = fn(args)
    body = json_stringify(
      {
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: {name: "infrastructure_template_list", arguments: args}
      }
    )
    told(settings, reading, "POST", "/mcp", body, nil)
  end
  out = ask({phase: "Planned", limit: 5})
  assert contains?(out[:body], "ns.waits")
  assert not contains?(ask({phase: "Ready"})[:body], "ns.waits")
  assert not contains?(ask({suspend: true})[:body], "ns.waits")
  assert not contains?(ask({suspend: true})[:body], "refused")
end
