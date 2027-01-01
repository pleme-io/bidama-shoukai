@moduledoc """
shoukai (照会, an inquiry) — every way to ask for what a model keeps, rendered from the model.

`inquiries` reads a touei model into its questions: a list and a get for each
entity, with the filters its indexes and relations allow. REST paths, GraphQL,
MCP tools, the command line and the OpenAPI document are those questions, and
`answer` is the one function behind them all. A new entity or field in the
model is on every surface with no code here. A source answers the
questions: `shoukai/postgres` asks tables and `shoukai/kubernetes` asks a
cluster's API. Nothing can be changed but through an action declared beside
the model in `shoukai/sashizu` and switched on; with none there is no way to write.

    map((q) -> q[:name], inquiries({entities: {run: {key: :id, fields: {id: {type: :text}}}}})) #=> ["run_get", "run_list"]
"""

use("eigyou/kyuuji")

use("jisho", [:merge])
use("kyohi", %i[ok? raised value])
use("moji", %i[camel_case pascal_case])
use("retsu", %i[find_first first flat_map is_empty size])

use(
  "shoukai/sashizu",
  %i[callers_known deeds perform person_named receipt_name spoken_for]
)

use("shoukai/toi", %i[asked columns inquiries many most question])
use("toriyose/outou")

@doc """
answer: a question answered by a source, a function from a question and its checked arguments to rows. A get answers one row or nil, and a list answers rows. What a source says when it fails goes to stderr by its kind alone, and never to the caller.
"""
def answer(source, q, given)
  known = asked(q, given)
  rows = begin
    source(q, known)
  rescue e
    write_stderr(
      unlines(["shoukai: the source did not answer: #{to_s(e.kind)}"])
    )
    raise(:source, "the source did not answer")
  end
  if q[:verb] == :get
    if is_empty(rows)
      nil
    else
      first(rows)
    end
  else
    rows
  end
end

def kept_where(name)
  if name == "id"
    "path"
  else
    "query"
  end
end

def arg_schema(name)
  if name == "limit"
    {type: "integer", minimum: 1, maximum: most, default: 50}
  else
    {type: "string"}
  end
end

@doc """
filter_schema: what the document says of one argument of a question: a filter has the type and the words of the column it asks for, so a client cannot ask for a word that does not exist.
"""
def filter_schema(model, q, name)
  field = field_of(model, q[:entity], name)
  if name == "id" or field[:type].nil?
    arg_schema(name)
  else
    column_schema(field[:type], assoc(field, :null, false))
  end
end

def field_schema(type)
  if type == :timestamp
    {type: "string", format: "date-time"}
  elsif type == :decimal
    {type: "string", format: "decimal"}
  elsif type == :int
    {type: "integer"}
  elsif type == :bool
    {type: "boolean"}
  else
    {type: "string"}
  end
end

def optional?(model, entity, name)
  field_of(model, entity, name)[:null] != false
end

@doc """
column_schema: what the document says of one column: its type, and the words it can be and what it means when the model has them, as `one_of` and `says`.

    column_schema(:text, {one_of: ["a"], null: false}) #=> {enum: ["a"], type: "string"}
    column_schema(:int, {says: "How many."}) #=> {anyOf: [{type: "integer"}, {type: "null"}], description: "How many."}
"""
def column_schema(type, field)
  words = field[:one_of] or []
  bare = if is_empty(words)
    field_schema(type)
  else
    assoc(field_schema(type), :enum, words)
  end
  whole = if field[:null] == false
    bare
  else
    {anyOf: [bare, {type: "null"}]}
  end
  if (field[:says] or "") == ""
    whole
  else
    assoc(whole, :description, field[:says])
  end
end

def field_of(model, entity, name)
  f = find_first(
    (e) -> to_s(first(e)) == name,
    map_entries(get(model[:entities], entity)[:fields])
  )
  if f.nil?
    {}
  else
    f[1]
  end
end

def object_schema(model, entity)
  cols = columns(model, entity)
  {
    type: "object",
    additionalProperties: false,
    required: map(
      first,
      filter((c) -> not optional?(model, entity, c[0]), cols)
    ),
    properties: reduce(
      fn(acc, c)
        assoc(acc, c[0], column_schema(c[1], field_of(model, entity, c[0])))
      end,
      {},
      cols
    )
  }
end

def refused_as(why)
  {
    description: why,
    content: {
      "application/json" => {schema: {"$ref" => "#/components/schemas/Refusal"}}
    }
  }
end

def operation(model, q)
  shape = {"$ref" => "#/components/schemas/#{pascal_case(to_s(q[:entity]))}"}
  body = if q[:verb] == :get
    shape
  else
    {type: "array", items: shape}
  end
  common = {
    "200" => {
      description: q[:says],
      content: {"application/json" => {schema: body}}
    },
    "400" => refused_as("The question is not one this service answers."),
    "401" => refused_as("The token is missing or wrong.")
  }
  {
    operationId: q[:name],
    summary: q[:says],
    parameters: map(
      fn(a)
        {
          name: a,
          in: kept_where(a),
          required: a == "id",
          schema: filter_schema(model, q, a)
        }
      end,
      q[:args]
    ),
    responses: if q[:verb] == :get
      assoc(common, "404", refused_as("There is no such row."))
    else
      common
    end
  }
end

def told_schema(deed, names)
  {
    type: "object",
    additionalProperties: false,
    required: names,
    properties: reduce(
      fn(acc, a)
        about = if a == "id"
          {}
        else
          {description: get(deed[:notes], a)}
        end
        assoc(acc, a, merge({type: "string", minLength: 1}, about))
      end,
      {},
      names
    )
  }
end

def receipt_schema()
  {
    type: "object",
    additionalProperties: false,
    required: %w[action id by],
    properties: {
      action: {type: "string"},
      id: {type: "string"},
      by: {type: "string"}
    }
  }
end

def deed_operation(d)
  {
    operationId: d[:name],
    summary: d[:says],
    parameters: [
      {name: "id", in: "path", required: true, schema: arg_schema("id")}
    ],
    requestBody: {
      required: size(d[:args]) > 1,
      content: {
        "application/json" => {
          schema: {"$ref" => "#/components/schemas/#{pascal_case(d[:name])}"}
        }
      }
    },
    responses: {
      "200" => {
        description: "It was done.",
        content: {
          "application/json" => {
            schema: {"$ref" => "#/components/schemas/#{receipt_name}"}
          }
        }
      },
      "400" => refused_as("What was said with it is not what it takes."),
      "401" => refused_as("The token is missing or wrong."),
      "403" => refused_as("This caller may not do it."),
      "404" => refused_as("There is no such thing to do it to."),
      "409" => refused_as("It cannot be done now, and nothing was changed."),
      "503" => refused_as("It is not known whether it was done.")
    }
  }
end

def served_by(power)
  if power.nil?
    []
  else
    power[:deeds]
  end
end

@doc """
power: what a desk can change: the actions that are switched on, as `shoukai/sashizu` checks them, the callers who have a token of their own, and `does`, which does one. With none switched on it is nil, and the desk only answers questions.

    power({entities: {}}, [], [], [], nil) #=> nil
"""
def power(model, declared, on, callers, does)
  served = deeds(model, declared, on)
  if is_empty(served)
    nil
  else
    {deeds: served, callers: callers_known(callers, served), does:}
  end
end

@doc """
openapi: the model's REST surface as an OpenAPI 3.1 document. Every question is a GET, and every action of `power` a POST.

    openapi({name: "x", version: 1, entities: {}}, "/api/v1")[:openapi] #=> "3.1.0"
"""
def openapi(model, prefix, power?)
  served = served_by(power)
  {
    openapi: "3.1.0",
    info: {title: model[:name], version: "#{model[:version]}.0.0"},
    security: [{token: []}],
    paths: reduce(
      fn(acc, q)
        assoc(
          acc,
          "#{prefix}#{replace(q[:path], ":id", "{id}")}",
          {get: operation(model, q)}
        )
      end,
      reduce(
        fn(acc, d)
          assoc(
            acc,
            "#{prefix}#{replace(d[:path], ":id", "{id}")}",
            {post: deed_operation(d)}
          )
        end,
        {},
        served
      ),
      inquiries(model)
    ),
    components: {
      securitySchemes: {token: {type: "http", scheme: "bearer"}},
      schemas: reduce(
        fn(acc, e)
          assoc(
            acc,
            pascal_case(to_s(first(e))),
            object_schema(model, first(e))
          )
        end,
        merge(
          {
            "Refusal" => {
              type: "object",
              required: ["refused"],
              properties: {refused: {type: "string"}}
            }
          },
          if is_empty(served)
            {}
          else
            reduce(
              fn(acc, d)
                assoc(
                  acc,
                  pascal_case(d[:name]),
                  told_schema(d, filter((a) -> a != "id", d[:args]))
                )
              end,
              {receipt_name => receipt_schema},
              served
            )
          end
        ),
        map_entries(model[:entities])
      )
    }
  }
end

def refusal_reply(e)
  kind = e.kind
  if kind == :bad_request
    eigyou::kyuuji::json(400, {refused: e.message})
  else
    eigyou::kyuuji::json(503, {refused: "the source did not answer"})
  end
end

def deed_reply(e)
  statuses = {
    bad_request: 400,
    forbidden: 403,
    not_found: 404,
    refused: 409,
    unsure: 503
  }
  eigyou::kyuuji::json(get(statuses, e.kind), {refused: e.message})
end

def said_with(req)
  if not is_empty(map_entries(eigyou::kyuuji::query_params(req) or {}))
    raise(:bad_request, "an action takes a JSON body and no query")
  end
  raw = req[:body] or ""
  body = if raw == ""
    {}
  else
    json_read(raw) rescue nil
  end
  if not map?(body) or has?(body, "id")
    raise(:bad_request, "the body is a JSON object, without the id")
  end
  assoc(body, "id", eigyou::kyuuji::param(req, "id"))
end

@doc """
deed_routes: a POST route for every action that is switched on, under a prefix.

    deed_routes(nil, "/api/v1") #=> []
"""
def deed_routes(power, prefix)
  map(
    fn(d)
      eigyou::kyuuji::route(
        "POST",
        "#{prefix}#{d[:path]}",
        fn(req)
          begin
            eigyou::kyuuji::json(
              200,
              perform(
                power[:does],
                d,
                said_with(req),
                req[:caller],
                req[:person]
              )
            )
          rescue e
            deed_reply(e)
          end
        end
      )
    end,
    served_by(power)
  )
end

def asked_of(req, q)
  reduce(
    fn(acc, a)
      v = eigyou::kyuuji::param(req, a)
      if v.nil?
        acc
      else
        assoc(acc, a, v)
      end
    end,
    strays_of(req, q),
    q[:args]
  )
end

def strays_of(req, q)
  reduce(
    (acc, e) -> assoc(acc, first(e), e[1]),
    {},
    filter(
      (e) -> not member?(first(e), q[:args]),
      map_entries(eigyou::kyuuji::query_params(req) or {})
    )
  )
end

@doc """
rest_routes: a GET route for every question, under a prefix.

    rest_routes({entities: {}}, nil, "/api/v1") #=> []
"""
def rest_routes(model, source, prefix)
  map(
    fn(q)
      eigyou::kyuuji::route(
        "GET",
        "#{prefix}#{q[:path]}",
        fn(req)
          begin
            out = answer(source, q, asked_of(req, q))
            if out.nil?
              eigyou::kyuuji::json(404, {refused: "there is no such row"})
            else
              eigyou::kyuuji::json(200, out)
            end
          rescue e
            refusal_reply(e)
          end
        end
      )
    end,
    inquiries(model)
  )
end

def camel_row(row)
  if row.nil?
    nil
  else
    reduce(
      (acc, e) -> assoc(acc, camel_case(first(e)), e[1]),
      {},
      map_entries(row)
    )
  end
end

def as_text(model)
  entities = reduce(
    fn(acc, e)
      fields = reduce(
        fn(fs, f)
          shown = if f[1][:type] == :decimal
            assoc(f[1], :type, :text)
          else
            f[1]
          end
          assoc(fs, first(f), shown)
        end,
        {},
        map_entries(e[1][:fields])
      )
      assoc(acc, first(e), assoc(e[1], :fields, fields))
    end,
    {},
    map_entries(model[:entities])
  )
  assoc(model, :entities, entities)
end

def snake_args(q, given)
  reduce(
    fn(acc, a)
      v = get(given, camel_case(a))
      if v.nil?
        acc
      else
        assoc(acc, a, v)
      end
    end,
    {},
    q[:args]
  )
end

@doc """
near: the entities a change to which can change the answer about one: itself, and all it is tied to by relations, however far.

    near({entities: {a: {}, b: {relations: {a: :a}}, c: {}}}, :a) #=> [:a, :b]
"""
def near(model, entity)
  spread(model, [entity])
end

def spread(model, seen)
  ties = flat_map(
    map_entries(model[:entities]),
    (e) -> map((r) -> [first(e), r[1]], map_entries(e[1][:relations] or {}))
  )
  touched = flat_map(
    ties,
    fn(t)
      if member?(t[0], seen) or member?(t[1], seen)
        t
      else
        []
      end
    end
  )
  wider = distinct(append(seen, touched))
  if size(wider) == size(seen)
    seen
  else
    spread(model, wider)
  end
end

def root_field(model, source, q, more?)
  type = pascal_case(to_s(q[:entity]))
  called = camel_case(to_s(q[:entity]))
  ask = (given) -> answer(source, q, snake_args(q, given))
  if q[:verb] == :get
    toriyose::outou::field(
      called,
      type,
      merge(
        {
          args: [toriyose::outou::arg("id", "ID!")],
          resolve: (_p, a, _c) -> camel_row(ask(a))
        },
        more or {}
      )
    )
  else
    toriyose::outou::field(
      camel_case(many(to_s(q[:entity]), get(model[:entities], q[:entity]))),
      "[#{type}!]!",
      merge(
        {
          args: map(
            fn(a)
              toriyose::outou::arg(
                camel_case(a),
                if a == "limit"
                  "Int"
                else
                  "String"
                end
              )
            end,
            q[:args]
          ),
          resolve: (_p, a, _c) -> map(camel_row, ask(a))
        },
        more or {}
      )
    )
  end
end

def relation_resolvers(model, source)
  flat_map(
    map_entries(model[:entities]),
    fn(e)
      flat_map(
        map_entries(e[1][:relations] or {}),
        fn(r)
          owner = pascal_case(to_s(first(e)))
          column = "#{to_s(first(r))}_id"
          one = question(model, r[1], :get)
          many = question(model, first(e), :list)
          [
            [
              "#{owner}.#{camel_case(to_s(first(r)))}",
              fn(p, _a, _c)
                camel_row(
                  answer(source, one, {"id" => get(p, camel_case(column))})
                )
              end
            ],
            [
              "#{pascal_case(to_s(r[1]))}.#{camel_case(to_s(first(e)))}s",
              fn(p, _a, _c)
                asked = assoc({"limit" => most}, column, p["id"])
                map(camel_row, answer(source, many, asked))
              end
            ]
          ]
        end
      )
    end
  )
end

def deed_field(power, d)
  toriyose::outou::field(
    camel_case(d[:name]),
    "#{receipt_name}!",
    {
      description: d[:says],
      args: map(
        (a) -> toriyose::outou::arg(camel_case(a), "String!"),
        d[:args]
      ),
      resolve: fn(_p, a, c)
        perform(
          power[:does],
          d,
          snake_args(d, a),
          (c or {})[:caller],
          (c or {})[:person]
        )
      end
    }
  )
end

def deed_types(power)
  served = served_by(power)
  if is_empty(served)
    []
  else
    [
      toriyose::outou::object_type(
        receipt_name,
        map((n) -> toriyose::outou::field(n, "String!"), %w[action id by])
      ),
      toriyose::outou::object_type(
        "Mutation",
        map((d) -> deed_field(power, d), served)
      )
    ]
  end
end

@doc """
graphql: the model as a GraphQL schema whose root has a field for every question, and a subscription for every one of them that answers it again when what it is about has changed. It has a mutation for every action of `power`, and none without one.

    contains?(toriyose::outou::sdl(graphql({name: "x", entities: {run: {key: :id, fields: {id: {type: :text, null: false}}}}}, nil)), "mutation") #=> false
"""
def graphql(model, source, power?)
  derived = toriyose::outou::from_teeburu(as_text(model))
  made = toriyose::outou::from_model(derived)
  if not is_empty(derived.refusals) or not is_empty(made.refusals)
    raise(:unserved, to_s(append(derived.refusals, made.refusals)))
  end
  kept = filter((t) -> t.name != "Query", made.types)
  root = toriyose::outou::object_type(
    "Query",
    map((q) -> root_field(model, source, q), inquiries(model))
  )
  told = toriyose::outou::object_type(
    "Subscription",
    map(
      fn(q)
        about = near(model, q[:entity])
        root_field(model, source, q, {subscribe: (_a, _c) -> about})
      end,
      inquiries(model)
    )
  )
  table = reduce(
    (acc, r) -> assoc(acc, r[0], r[1]),
    {},
    relation_resolvers(model, source)
  )
  toriyose::outou::schema(
    {
      types: append(
        toriyose::outou::with_resolvers(kept, table),
        [root, told],
        deed_types(power)
      )
    }
  )
end

def live_path()
  "/graphql/live"
end

def event_text(position, name, data)
  unlines(
    [
      "retry: 1000",
      "id: #{position}",
      "event: #{name}",
      "data: #{json_stringify(data)}",
      ""
    ]
  )
end

def events(body)
  r = eigyou::kyuuji::response(200, "text/event-stream", body)
  assoc(r, :headers, assoc(r[:headers], "Cache-Control", "no-store"))
end

@doc """
told: one turn of a stream of server-sent events: it waits with `listen` for a change to `about` since the position `seen`, and answers at most one event, made by `respond`. The answer then ends and the browser comes back by itself with the position it was given, so nothing is held for a caller who is away. A `respond` that could not answer keeps the old position: the caller asks again.

    quiet = (_about, _seen) -> {position: "7", changed: false}
    contains?(told([:run], "7", quiet, (_h) -> nil)[:body], "data:") #=> false
"""
def told(about, seen, listen, respond)
  heard = listen(about, seen)
  if not heard[:changed]
    events(unlines(["retry: 1000", ": nothing new", ""]))
  else
    answered = respond(heard)
    if answered["errors"].nil? and answered[:errors].nil?
      events(event_text(heard[:position], "next", answered))
    else
      events(event_text(seen or "", "trouble", {refused: "ask again"}))
    end
  end
end

@doc """
subscription_of: the subscription that answers a list again, with the fragments its rows are asked through. Nobody writes one by hand.

    subscription_of("runs", 1, ["card"]) #=> "subscription { runs(limit: 1) { ...card } }"
"""
def subscription_of(name, limit, fragments)
  spreads = join(map((f) -> "...#{f}", fragments), " ")
  "subscription { #{name}(limit: #{limit}) { #{spreads} } }"
end

@doc """
subscribed: a subscription read and made ready on a schema, as `toriyose/outou` makes it: `source`, the entities it is about, and `respond`, which answers it again.
"""
def subscribed(sc, text)
  doc = toriyose::outou::parse(text)
  if ok?(doc)
    toriyose::outou::subscribe(sc, value(doc))
  else
    doc
  end
end

@doc """
live: a subscription over server-sent events, as one handler. `listen` is given the entities a subscription is about and the last position the caller saw, nil for none; it waits a while and answers `{position:, changed:}`.
"""
def live(model, source, listen)
  sc = graphql(model, source)
  fn(req)
    asked = eigyou::kyuuji::query_param(req, "query") or ""
    made = subscribed(sc, eigyou::kyuuji::form_decoded(asked))
    if not ok?(made)
      eigyou::kyuuji::json(400, {errors: toriyose::outou::errors_of(made)})
    else
      seen = eigyou::kyuuji::header(req, "Last-Event-ID")
      told(value(made).source, seen, listen, value(made).respond)
    end
  end
end

@doc """
tools: an MCP tool for every question, with its arguments as a closed JSON Schema.

    tools({entities: {}}) #=> []
"""
def tools(model)
  map(
    fn(q)
      eigyou::kyuuji::mcp_tool(
        q[:name],
        q[:says],
        {
          type: "object",
          additionalProperties: false,
          required: if q[:verb] == :get
            ["id"]
          else
            []
          end,
          properties: reduce(
            (acc, a) -> assoc(acc, a, filter_schema(model, q, a)),
            {},
            q[:args]
          )
        }
      )
    end,
    inquiries(model)
  )
end

def deed_tools(served)
  map(
    fn(d)
      eigyou::kyuuji::mcp_tool(d[:name], d[:says], told_schema(d, d[:args]))
    end,
    served
  )
end

@doc """
mcp: the MCP server that answers those tools, and does the actions of `power` that this caller may do. It shows no others.

    mcp({name: "x", version: 1, entities: {}}, nil)[:name] #=> "x"
"""
def mcp(model, source, power?, caller?, person?)
  mine = filter((d) -> member?(caller, d[:callers]), served_by(power))
  eigyou::kyuuji::mcp_server(
    model[:name],
    "#{model[:version]}.0.0",
    append(tools(model), deed_tools(mine)),
    fn(name, given)
      q = find_first((x) -> x[:name] == name, inquiries(model))
      d = find_first((x) -> x[:name] == name, mine)
      if not q.nil?
        json_stringify(answer(source, q, given or {}))
      elsif not d.nil?
        json_stringify(perform(power[:does], d, given or {}, caller, person))
      else
        raise(:bad_request, "there is no tool #{name}")
      end
    end
  )
end

@doc """
guarded: `token` and `callers` are values, or functions asked at every request, so a changed token counts at once and an old one no more. A handler that answers only a caller who sends `Authorization: Bearer` with the token, or with the token of one of `callers`, whose name then goes with the request as `:caller`. The first token has no name, so it can ask and never act. A caller with `speaks_for` names the person in `X-On-Behalf-Of`, who goes with the request as `:person`; one it may not name is refused, and so is a name from anybody else. Anyone else is told that a token is needed and nothing more.
"""
def guarded(token, handler, callers?)
  held(token, callers)
  fn(req)
    known = held(token, callers) rescue nil
    sent = blake3_hex(eigyou::kyuuji::header(req, "Authorization") or "")
    caller = if not known.nil?
      find_first((n) -> n[0] == sent, known)
    end
    if known.nil?
      eigyou::kyuuji::json(503, {refused: "who may ask cannot be read now"})
    elsif caller.nil?
      eigyou::kyuuji::json(401, {refused: "a token is needed"})
    else
      person = asks_for(caller[1], eigyou::kyuuji::header(req, spoken_for))
      if person == :stranger
        eigyou::kyuuji::json(
          403,
          {refused: "this caller may not ask for that person"}
        )
      else
        handler(merge(req, {caller: caller[1][:name], person:}))
      end
    end
  end
end

def told_now(x)
  if procedure?(x)
    x()
  else
    x
  end
end

def held(token, callers)
  text = told_now(token) or ""
  if size(chars(text)) < 20
    raise(:bad_credential, "the api's token is at least 20 characters")
  end
  want = blake3_hex("Bearer #{text}")
  named = map(
    (c) -> [blake3_hex("Bearer #{c[:token]}"), c],
    told_now(callers) or []
  )
  if member?(want, map(first, named))
    raise(:bad_credential, "a caller has the token that only asks")
  end
  cons([want, {}], named)
end

def asks_for(caller, said)
  if said.nil?
    if caller[:speaks_for].nil?
      nil
    else
      :nobody
    end
  else
    person_named(said, caller[:speaks_for] or []) or :stranger
  end
end

@doc """
most_asked: the most questions one GraphQL request may hold, wherever they stand in it, when a desk names no other number.

    most_asked #=> 10
"""
def most_asked()
  10
end

def asks_in(names, node)
  below = flat_map(node[:selections] or [], (n) -> asks_in(names, n))
  if node[:kind] == :field and member?(node[:name], names)
    cons(node[:name], below)
  else
    below
  end
end

@doc """
asks_of: the questions a GraphQL text asks, one for each place that names one; none for a text that cannot be read.

    asks_of({entities: {run: {key: :id, fields: {id: {type: :text}}}}}, "{ a: runs { id } b: runs { id } }") #=> ["runs", "runs"]
"""
def asks_of(model, text)
  names = flat_map(
    map_entries(model[:entities]),
    fn(e)
      one = camel_case(to_s(first(e)))
      [one, camel_case(many(to_s(first(e)), e[1]))]
    end
  )
  doc = toriyose::outou::parse(text)
  if ok?(doc)
    flat_map(
      append(
        toriyose::outou::operations(value(doc)),
        toriyose::outou::fragment_defs(value(doc))
      ),
      (n) -> asks_in(names, n)
    )
  else
    []
  end
end

def graphql_routes(model, sc, most?)
  limit = most or most_asked
  h = fn(req)
    params = toriyose::outou::http_params(req)
    asks = if ok?(params)
      asks_of(model, value(params).query)
    else
      []
    end
    if size(asks) > limit
      eigyou::kyuuji::json(
        400,
        {errors: [{message: "one request asks at most #{limit} questions"}]}
      )
    else
      toriyose::outou::http_answer(sc, req)
    end
  end
  map((m) -> eigyou::kyuuji::route(m, "/graphql", h), %w[GET POST])
end

def surface_routes(model, source, listen, power, most?)
  prefix = "/api/v1"
  {
    rest: fn()
      append(rest_routes(model, source, prefix), deed_routes(power, prefix))
    end,
    spec: fn()
      [
        eigyou::kyuuji::route(
          "GET",
          "#{prefix}/openapi.json",
          (_req) -> eigyou::kyuuji::json(200, openapi(model, prefix, power))
        )
      ]
    end,
    graphql: fn()
      asked = graphql_routes(model, graphql(model, source, power), most)
      if listen.nil?
        asked
      else
        cons(
          eigyou::kyuuji::route("GET", live_path, live(model, source, listen)),
          asked
        )
      end
    end,
    mcp: fn()
      server = fn(req)
        h = eigyou::kyuuji::mcp_handler(
          mcp(model, source, power, req[:caller], req[:person])
        )
        h(req)
      end
      map((m) -> eigyou::kyuuji::route(m, "/mcp", server), %w[GET POST])
    end
  }
end

@doc """
desk: the network surfaces that are named, as one handler behind one token: `:rest` and its document `:spec` under `/api/v1`, `:graphql` at `/graphql`, with its subscriptions at `/graphql/live` when there is a `listen` for them, `:mcp` at `/mcp`. A surface that is not named is not there. The actions of `power` are on every one of them, each for the callers it names; without a `power` nothing can be changed. `callers` stands in for those of `power`, as a function when they may change while it runs. `most` is how many questions one GraphQL request may hold.
"""
def desk(model, source, token, surfaces, listen?, power?, callers?, most?)
  known = surface_routes(model, source, listen, power, most)
  routes = flat_map(
    filter((s) -> not member?(s, %i[data cli]), surfaces),
    fn(s)
      build = get(known, s)
      if build.nil?
        raise(:unknown_surface, "there is no surface #{to_s(s)}")
      end
      build()
    end
  )
  app = eigyou::kyuuji::router(routes)
  named = if not callers.nil?
    callers
  elsif power.nil?
    []
  else
    power[:callers]
  end
  guarded(token, (req) -> eigyou::kyuuji::dispatch(app, req), named)
end

@doc """
asked_line: a command line as a question and its arguments: the entity, `list` or `get`, then `--name value` pairs. The verb of an action of `power` is read the same way, and comes back as `deed:` in place of `question:`.

    asked_line({entities: {run: {key: :id, fields: {id: {type: :text}}}}}, ["run", "get", "--id", "7"])[:given] #=> {"id" => "7"}
"""
def asked_line(model, words, power?)
  served = served_by(power)
  names = map((x) -> x[:name], append(inquiries(model), served))
  known = join(map((n) -> replace(n, "_", " "), names), ", ")
  if size(words) < 2
    raise(:usage, "ask one of: #{known}")
  end
  name = "#{words[0]}_#{words[1]}"
  q = find_first((x) -> x[:name] == name, inquiries(model))
  d = find_first((x) -> x[:name] == name, served)
  if not q.nil?
    {question: q, given: pairs(drop(2, words), {})}
  elsif not d.nil?
    {deed: d, given: pairs(drop(2, words), {})}
  else
    raise(:usage, "there is no #{words[0]} #{words[1]}; ask one of: #{known}")
  end
end

def pairs(left, acc)
  if is_empty(left)
    acc
  elsif size(left) == 1 or not starts_with?(left[0], "--")
    raise(:usage, "after the question come pairs: --name value")
  else
    name = replace(drop_dashes(left[0]), "-", "_")
    pairs(drop(2, left), assoc(acc, name, left[1]))
  end
end

def drop_dashes(word)
  join(drop(2, chars(word)), "")
end

def shop()
  {
    name: "shop",
    version: 1,
    entities: {
      run: {
        key: :id,
        fields: {
          id: {type: :text, null: false},
          day: {type: :text, null: false},
          began_at: {type: :timestamp, null: false}
        },
        indexes: [[:day]]
      },
      order: {
        key: :id,
        fields: {
          id: {type: :text, null: false},
          money: {type: :decimal, null: true}
        },
        relations: {run: :run}
      }
    }
  }
end

def shelf(q, _given)
  if q[:entity] == :run
    [
      {
        "id" => "r1",
        "day" => "2026-12-28",
        "began_at" => "2026-12-28T15:05:00.000Z"
      }
    ]
  else
    [{"id" => "o1", "money" => "10.00", "run_id" => "r1"}]
  end
end

def all_of_them()
  %i[data graphql rest mcp cli spec]
end

def token()
  "0123456789abcdef0123456789abcdef"
end

def call(method, path, query, body, auth)
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request(method, path, query),
    [["Authorization", auth], %w[Content-Type application/json]]
  )
  h = desk(shop, shelf, token, all_of_them)
  h(assoc(req, :body, body))
end

test "a caller without the token learns nothing"
  paths = %w[/api/v1/runs /api/v1/openapi.json /graphql /mcp /nowhere]
  said = map((p) -> call("GET", p, "", "", "Bearer wrong")[:status], paths)
  assert distinct(said) == [401]
  assert raised(() -> guarded("short", nil)) == :bad_credential
end

test "every surface answers the same question the same way"
  auth = "Bearer #{token}"
  rest = call("GET", "/api/v1/orders", "", "", auth)
  assert json_read(rest[:body])[0]["money"] == "10.00"
  asked = json_stringify(
    {query: "{ orders { id money run { day } } runs { orders { id } } }"}
  )
  g = json_read(call("POST", "/graphql", "", asked, auth)[:body])
  assert g["errors"].nil?
  assert g["data"]["orders"][0]["money"] == "10.00"
  assert g["data"]["orders"][0]["run"]["day"] == "2026-12-28"
  assert g["data"]["runs"][0]["orders"][0]["id"] == "o1"
  rpc = json_stringify(
    {
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: {name: "order_list", arguments: {}}
    }
  )
  m = call("POST", "/mcp", "", rpc, auth)
  assert contains?(m[:body], "10.00")
end

test "a stray query word, a missing row and a source that is down each say so"
  auth = "Bearer #{token}"
  assert call("GET", "/api/v1/runs", "dya=1", "", auth)[:status] == 400
  gone = (_s, _p) -> []
  h = desk(shop, gone, token, all_of_them)
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request("GET", "/api/v1/runs/none", ""),
    [["Authorization", auth]]
  )
  assert h(req)[:status] == 404
  down = desk(
    shop,
    (_s, _p) -> raise(:net, "the secret address"),
    token,
    all_of_them
  )
  out = down(req)
  assert out[:status] == 503
  assert not contains?(out[:body], "secret")
end

test "the command line asks the same questions"
  a = asked_line(shop, %w[run list --day 2026-12-28])
  assert a[:question][:name] == "run_list"
  assert a[:given] == {"day" => "2026-12-28"}
  assert raised(() -> asked_line(shop, %w[run buy])) == :usage
  assert raised(() -> asked_line(shop, %w[run list --day])) == :usage
end

test "a surface that is not named is not there"
  h = desk(shop, shelf, token, [:rest])
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request("GET", "/api/v1/openapi.json", ""),
    [["Authorization", "Bearer #{token}"]]
  )
  assert h(req)[:status] == 404
  assert raised(() -> desk(shop, shelf, token, [:soap])) == :unknown_surface
end

test "an MCP tool names every argument it takes and closes the list"
  shown = map((x) -> x["inputSchema"], tools(shop))
  assert map((x) -> x[:additionalProperties], shown) ==
    map((_x) -> false, shown)
  assert not is_empty(shown)
end

test "a broken source says nothing about itself on any surface"
  leak = "the secret address"
  h = desk(shop, (_s, _p) -> raise(:net, leak), token, all_of_them)
  auth = "Bearer #{token}"
  sent = fn(path, body)
    req = eigyou::kyuuji::with_headers(
      eigyou::kyuuji::request("POST", path, ""),
      [["Authorization", auth], %w[Content-Type application/json]]
    )
    h(assoc(req, :body, json_stringify(body)))[:body]
  end
  g = sent("/graphql", {query: "{ runs { id } }"})
  m = sent(
    "/mcp",
    {
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: {name: "run_list", arguments: {}}
    }
  )
  assert contains?(g, "the source did not answer")
  assert contains?(m, "the source did not answer")
  assert not contains?("#{g}#{m}", "secret")
end

test "money is text in the document, and a missing amount is null"
  money = object_schema(shop, :order)[:properties]
  assert money["money"] ==
    {anyOf: [{type: "string", format: "decimal"}, {type: "null"}]}
end

test "the document says where each argument goes, what each type is, and how it refuses"
  doc = openapi(shop, "/api/v1")
  one = doc[:paths]["/api/v1/runs/{id}"][:get]
  many = doc[:paths]["/api/v1/runs"][:get]
  assert map((p) -> [p[:name], p[:in], p[:required]], one[:parameters]) ==
    [["id", "path", true]]
  assert distinct(map((p) -> p[:in], many[:parameters])) == ["query"]
  assert has?(one[:responses], "404")
  assert not has?(many[:responses], "404")
  shown = many[:responses]["200"][:content]
  assert shown["application/json"][:schema][:type] == "array"
  assert contains?(
    json_stringify(refused_as("why")),
    "#/components/schemas/Refusal"
  )
  words = {
    name: "x",
    entities: {
      run: {
        key: :id,
        fields: {
          id: {type: :text, null: false},
          phase: {type: :text, null: true, one_of: ["Ready"], says: "Where."},
          on: {type: :bool, null: true}
        },
        indexes: [[:phase], [:on]]
      }
    }
  }
  q = question(words, :run, :list)
  assert filter_schema(words, q, "phase") ==
    {type: "string", enum: ["Ready"], description: "Where."}
  assert filter_schema(words, q, "on") == {type: "boolean"}
  assert filter_schema(words, q, "limit")[:default] == 50
  assert filter_schema(words, q, "id") == {type: "string"}
  assert field_schema(:timestamp)[:format] == "date-time"
  assert field_schema(:int) == {type: "integer"}
  assert field_schema(:bool) == {type: "boolean"}
end

test "a question with something missing says what"
  one = question(shop, :run, :get)
  assert raised(() -> asked(one, {})) == :bad_request
  assert raised(() -> asked_line(shop, ["run"])) == :usage
  call_tool = mcp(shop, shelf)[:call]
  assert raised(() -> call_tool("run_buy", {})) == :bad_request
end

test "GraphQL passes only what was asked, and a missing row is null"
  many = question(shop, :run, :list)
  assert snake_args(many, {"day" => "d", "limit" => nil}) == {"day" => "d"}
  none = graphql(shop, (_s, _p) -> [])
  out = toriyose::outou::request(none, "{ run(id: \"x\") { id } }")
  assert out == {data: {"run" => nil}}
end

test "a model with a type no surface can say is refused, not served in part"
  odd = {
    name: "odd",
    version: 1,
    entities: {
      thing: {
        key: :id,
        fields: {
          id: {type: :text, null: false},
          blob: {type: :bytes, null: false}
        }
      }
    }
  }
  assert raised(() -> graphql(odd, nil)) == :unserved
end

def asked_live(source, listen, query, seen)
  h = live(shop, source, listen)
  h(
    eigyou::kyuuji::with_headers(
      eigyou::kyuuji::request(
        "GET",
        live_path,
        "query=#{eigyou::kyuuji::form_encoded(query)}"
      ),
      if seen.nil?
        []
      else
        [["Last-Event-ID", seen]]
      end
    )
  )
end

test "a subscription answers like the question of the same name, as one event"
  new = (_about, _seen) -> {position: "8", changed: true}
  out = asked_live(shelf, new, "subscription { orders { id money } }", nil)
  assert out[:status] == 200
  assert out[:headers]["Content-Type"] == "text/event-stream"
  assert contains?(out[:body], "id: 8")
  assert contains?(out[:body], "10.00")
end

test "a subscription waits on what can change its answer, and a caller with nothing new is told nothing"
  assert near(shop, :order) == %i[order run]
  apart = {
    entities: {a: {}, b: {relations: {a: :a}}, c: {}, d: {relations: {c: :c}}}
  }
  assert near(apart, :a) == %i[a b]
  quiet = (_about, _seen) -> {position: "7", changed: false}
  asked = "subscription { runs { id } }"
  still = asked_live(shelf, quiet, asked, "7")
  assert still[:status] == 200
  assert not contains?(still[:body], "data:")
  new = (_about, _seen) -> {position: "8", changed: true}
  down = (_s, _p) -> raise(:net, "the secret address")
  lost = asked_live(down, new, asked, "7")
  assert contains?(lost[:body], "id: 7")
  assert contains?(lost[:body], "event: trouble")
  assert not contains?(lost[:body], "secret")
  first_time = asked_live(down, new, asked, nil)
  assert not contains?(first_time[:body], "id: 8")
end

test "what is not a subscription is refused, and without a listener there is none"
  new = (_about, _seen) -> {position: "8", changed: true}
  map(
    (q) -> assert asked_live(shelf, new, q, nil)[:status] == 400,
    ["{ runs { id } }", "subscription { nothing { id } }", "subscription {", ""]
  )
  auth = [["Authorization", "Bearer #{token}"]]
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request("GET", live_path, "query=x"),
    auth
  )
  without = desk(shop, shelf, token, all_of_them)
  with = desk(shop, shelf, token, all_of_them, new)
  assert without(req)[:status] == 404
  assert with(req)[:status] == 400
end

def ana()
  {name: "ana", token: "ana-0123456789abcdef0123456789"}
end

def bo()
  {name: "bo", token: "bo-0123456789abcdef0123456789"}
end

def declared()
  [
    {
      name: "approve",
      entity: :order,
      args: {"plan_hash" => "the hash of the plan that waits"},
      callers: ["ana"],
      says: "Approve one plan."
    },
    {name: "pause", entity: :run, callers: ["ana"], says: "Pause a run."}
  ]
end

def acting(on, does)
  desk(
    shop,
    shelf,
    token,
    all_of_them,
    nil,
    power(shop, declared, on, [ana, bo], does)
  )
end

def sent_by(h, who, method, path, body)
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request(method, path, ""),
    [["Authorization", "Bearer #{who}"], %w[Content-Type application/json]]
  )
  h(assoc(req, :body, body))
end

def tool_call(name, given)
  json_stringify(
    {
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: {name:, arguments: given}
    }
  )
end

def approval(id)
  json_stringify(
    {
      query: "mutation($i: String!) { orderApprove(id: $i, planHash: \"h1\") { action id by } }",
      variables: {i: id}
    }
  )
end

def echoed(deed, known, caller)
  raise(:refused, json_stringify([deed[:name], known, caller]))
end

test "a write is asked only through an action the model declares, by a caller it names"
  h = acting(["order_approve"], echoed)
  want = json_stringify(
    ["order_approve", {"id" => "o1", "plan_hash" => "h1"}, "ana"]
  )
  path = "/api/v1/orders/o1/approve"
  said = json_stringify({plan_hash: "h1"})
  rest = sent_by(h, ana[:token], "POST", path, said)
  assert rest[:status] == 409
  assert json_read(rest[:body])["refused"] == want
  asked = json_read(
    sent_by(h, ana[:token], "POST", "/graphql", approval("o1"))[:body]
  )
  assert asked["errors"][0]["message"] == want
  tool = tool_call("order_approve", {id: "o1", plan_hash: "h1"})
  told = json_read(sent_by(h, ana[:token], "POST", "/mcp", tool)[:body])
  assert told["result"]["content"][0]["text"] == want
  never = acting(["order_approve"], (_d, _k, _c) -> raise(:refused, "touched"))
  map(
    fn(who)
      assert sent_by(never, who, "POST", path, said)[:status] == 403
      g = sent_by(never, who, "POST", "/graphql", approval("o1"))[:body]
      m = sent_by(never, who, "POST", "/mcp", tool)[:body]
      assert contains?(g, "may not do")
      assert contains?(m, "no tool named")
      assert not contains?("#{g}#{m}", "touched")
    end,
    [token, bo[:token]]
  )
  assert sent_by(never, "wrong", "POST", path, said)[:status] == 401
end

test "an action that is done answers with a receipt on every surface"
  h = acting(["order_approve"], (_d, _k, _c) -> nil)
  want = {"action" => "order_approve", "id" => "o1", "by" => "ana"}
  said = json_stringify({plan_hash: "h1"})
  rest = sent_by(h, ana[:token], "POST", "/api/v1/orders/o1/approve", said)
  assert rest[:status] == 200
  assert json_read(rest[:body]) == want
  g = json_read(
    sent_by(h, ana[:token], "POST", "/graphql", approval("o1"))[:body]
  )
  assert g["data"]["orderApprove"] == want
  tool = tool_call("order_approve", {id: "o1", plan_hash: "h1"})
  m = json_read(sent_by(h, ana[:token], "POST", "/mcp", tool)[:body])
  assert json_read(m["result"]["structuredContent"]) == want
end

test "an action that is not switched on is not on any surface"
  assert power(shop, declared, [], [], nil).nil?
  h = acting(["order_approve"], (_d, _k, _c) -> nil)
  at = (path, body) -> sent_by(h, ana[:token], "POST", path, body)
  assert member?(at("/api/v1/runs/r1/pause", "")[:status], [404, 405])
  asked = json_stringify({query: "mutation { runPause(id: \"r1\") { id } }"})
  assert at("/graphql", asked)[:status] == 400
  assert contains?(
    at("/mcp", tool_call("run_pause", {id: "r1"}))[:body],
    "no tool named"
  )
  doc = json_stringify(
    openapi(
      shop,
      "/api/v1",
      power(shop, declared, ["order_approve"], [ana], nil)
    )
  )
  assert contains?(doc, "order_approve") and not contains?(doc, "run_pause")
  assert raised(() -> asked_line(shop, %w[run pause --id r1])) == :usage
  none = desk(shop, shelf, token, all_of_them)
  assert sent_by(none, token, "POST", "/graphql", approval("o1"))[:status] ==
    400
  assert not contains?(json_stringify(openapi(shop, "/api/v1")), "\"post\"")
end

test "an action over REST takes its body alone, and says how it was refused"
  path = "/api/v1/orders/o1/approve"
  h = acting(["order_approve"], (_d, _k, _c) -> nil)
  map(
    (b) -> assert sent_by(h, ana[:token], "POST", path, b)[:status] == 400,
    [
      "",
      "[]",
      "{",
      json_stringify({plan_hash: "h", id: "o2"}),
      json_stringify({plan_hash: "h", force: "yes"})
    ]
  )
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request("POST", path, "plan_hash=h"),
    [["Authorization", "Bearer #{ana[:token]}"]]
  )
  assert h(assoc(req, :body, json_stringify({plan_hash: "h"})))[:status] == 400
  code = fn(kind)
    d = acting(["order_approve"], (_d, _k, _c) -> raise(kind, "the secret"))
    sent_by(d, ana[:token], "POST", path, json_stringify({plan_hash: "h"}))
  end
  assert code(:not_found)[:status] == 404
  assert code(:net)[:status] == 503
  assert contains?(code(:net)[:body], "not known")
  assert not contains?(code(:net)[:body], "secret")
end

test "a name sent with a request is not believed"
  seen = guarded(token, (req) -> to_s(req[:caller]), [ana])
  req = eigyou::kyuuji::with_headers(
    eigyou::kyuuji::request("GET", "/", ""),
    [["Authorization", "Bearer #{token}"]]
  )
  assert seen(assoc(req, :caller, "ana")) == to_s(nil)
  assert raised(() -> guarded(ana[:token], nil, [ana])) == :bad_credential
end

test "the command line and the document know an action that is switched on"
  p = power(shop, declared, ["order_approve"], [ana], nil)
  line = asked_line(shop, %w[order approve --id o1 --plan-hash h1], p)
  assert line[:deed][:name] == "order_approve"
  assert line[:given] == {"id" => "o1", "plan_hash" => "h1"}
  doc = openapi(shop, "/api/v1", p)
  post = doc[:paths]["/api/v1/orders/{id}/approve"][:post]
  body = post[:requestBody]
  assert body[:required]
  assert body[:content]["application/json"][:schema] ==
    {"$ref" => "#/components/schemas/OrderApprove"}
  shown = doc[:components][:schemas]["OrderApprove"]
  assert shown[:required] == ["plan_hash"]
  assert shown[:additionalProperties] == false
end

test "subscription_of"
  assert subscription_of("runs", 1, ["card"]) ==
    "subscription { runs(limit: 1) { ...card } }"
end

test "rest_routes"
  assert rest_routes({entities: {}}, nil, "/api/v1") == []
end

test "deed_routes"
  assert deed_routes(nil, "/api/v1") == []
end

test "a caller speaks only for the people it may name, on every surface"
  agent = {
    name: "agent",
    token: "agent-0123456789abcdef0123456789",
    speaks_for: ["@x.io"]
  }
  open = map((d) -> assoc(d, :callers, %w[ana agent]), declared)
  p = power(shop, open, ["order_approve"], [ana, agent], echoed)
  h = desk(shop, shelf, token, all_of_them, nil, p)
  sent = fn(who, person, path, body)
    names = if person.nil?
      []
    else
      [["X-On-Behalf-Of", person]]
    end
    req = eigyou::kyuuji::with_headers(
      eigyou::kyuuji::request("POST", path, ""),
      append(
        [["Authorization", "Bearer #{who}"], %w[Content-Type application/json]],
        names
      )
    )
    h(assoc(req, :body, body))
  end
  path = "/api/v1/orders/o1/approve"
  said = json_stringify({plan_hash: "h1"})
  tool = tool_call("order_approve", {id: "o1", plan_hash: "h1"})
  map(
    fn(way)
      out = sent(agent[:token], "Eve@x.io", way[0], way[1])[:body]
      assert contains?(out, "agent, naming eve@x.io")
      alone = sent(agent[:token], nil, way[0], way[1])[:body]
      assert contains?(alone, "acts for a person")
    end,
    [[path, said], ["/graphql", approval("o1")], ["/mcp", tool]]
  )
  assert sent(agent[:token], "eve@y.io", path, said)[:status] == 403
  assert sent(ana[:token], "eve@x.io", path, said)[:status] == 403
  assert sent(token, "eve@x.io", path, said)[:status] == 403
end

test "a token counts from the request after it changed, and an old one no more"
  old = "old-0123456789abcdef0123456789"
  new = "new-0123456789abcdef0123456789"
  file = path_join(temp_dir("token"), "token")
  write_file(file, old)
  h = guarded(
    () -> read_file(file),
    (_req) -> eigyou::kyuuji::text(200, "in"),
    []
  )
  status = (t) -> sent_by(h, t, "GET", "/", "")[:status]
  assert [status(old), status(new)] == [200, 401]
  write_file(file, new)
  assert [status(old), status(new)] == [401, 200]
  write_file(file, "")
  assert [status(old), status(new), status("")] == [503, 503, 503]
  assert not contains?(sent_by(h, new, "GET", "/", "")[:body], "token")
  one = desk(shop, shelf, token, [:rest], nil, nil, () -> [ana])
  assert sent_by(one, ana[:token], "GET", "/api/v1/runs", "")[:status] == 200
  assert sent_by(one, bo[:token], "GET", "/api/v1/runs", "")[:status] == 401
end

test "one request asks only so many questions, wherever they stand in it"
  auth = "Bearer #{token}"
  runs = (n) -> join(map((i) -> "a#{i}: runs { id }", range(0, n)), " ")
  status = fn(text)
    call("POST", "/graphql", "", json_stringify({query: text}), auth)[:status]
  end
  assert status("{ #{runs(most_asked)} }") == 200
  assert status("{ #{runs(most_asked + 1)} }") == 400
  assert status("{ ...F } fragment F on Query { #{runs(most_asked + 1)} }") ==
    400
  assert status("{ ... on Query { #{runs(most_asked + 1)} } }") == 400
  few = desk(shop, shelf, token, [:graphql], nil, nil, nil, 2)
  told = fn(n)
    text = json_stringify({query: "{ #{runs(n)} }"})
    sent_by(few, token, "POST", "/graphql", text)[:status]
  end
  assert [told(2), told(3)] == [200, 400]
  assert asks_of(shop, "{ runs { orders { run { id } } } }") ==
    %w[runs orders run]
  assert asks_of(shop, "{") == []
  assert call("POST", "/graphql", "", "[", auth)[:status] == 400
end
