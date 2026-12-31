@moduledoc """
shoukai/sashizu (指図, an instruction) — what a model lets a caller do, declared beside it: the entity it is done to, what must be said with it, and who may. Nothing else can be done, and what is declared is off until the service that serves it names it.

    deeds({entities: {}}, [], []) #=> []
"""

use("kyohi", [:raised])
use("moji", [:pascal_case])
use("retsu", %i[first flat_map is_empty size])
use("shoukai/toi", [:many])

@doc """
receipt_name: the type a deed answers with, so no entity may have this name.

    receipt_name #=> "Receipt"
"""
def receipt_name()
  "Receipt"
end

def unfit(why)
  raise(:bad_deed, why)
end

def fit(model, d)
  called = "#{to_s(d[:entity])}_#{d[:name]}"
  if get(model[:entities], d[:entity]).nil?
    unfit("#{called} is done to an entity the model does not have")
  end
  if member?(d[:name], %w[get list])
    unfit("#{called} has the name of a question")
  end
  if is_empty(d[:callers] or [])
    unfit("#{called} names no caller who may")
  end
  if member?("id", map(first, map_entries(d[:args] or {})))
    unfit("#{called} always takes an id and does not declare one")
  end
  {
    name: called,
    entity: d[:entity],
    path: "/#{many(to_s(d[:entity]), get(model[:entities], d[:entity]))}/:id/#{d[:name]}",
    args: cons("id", map(first, map_entries(d[:args] or {}))),
    notes: d[:args] or {},
    callers: d[:callers],
    says: d[:says]
  }
end

@doc """
deeds: the declared actions that are switched on, each checked against the model. `declared` holds, for each, its `name`, its `entity`, `args` (a name and what it means, every one of them needed), the `callers` who may, and what it `says`. `on` names those that are served, as `<entity>_<name>`.

    d = {name: "pause", entity: :run, callers: ["ana"], says: "Pause a run."}
    m = {entities: {run: {key: :id, fields: {id: {type: :text}}}}}
    map((x) -> x[:path], deeds(m, [d], ["run_pause"])) #=> ["/runs/:id/pause"]
    deeds(m, [d], []) #=> []
"""
def deeds(model, declared, on)
  all = map((d) -> fit(model, d), declared)
  names = map((d) -> d[:name], all)
  if size(distinct(names)) != size(names)
    unfit("two actions have one name")
  end
  unknown = filter((n) -> not member?(n, names), on)
  if not is_empty(unknown)
    unfit("#{first(unknown)} is switched on and not declared")
  end
  taken = filter(
    (e) -> pascal_case(to_s(first(e))) == receipt_name,
    map_entries(model[:entities])
  )
  if not is_empty(on) and not is_empty(taken)
    unfit("an entity has the name of what an action answers with")
  end
  filter((d) -> member?(d[:name], on), all)
end

@doc """
told_with: what a deed is told, checked: every argument it takes as text that is not empty, and none it does not take.

    raised(() -> told_with({name: "x", args: ["id"]}, {})) #=> :bad_request
"""
def told_with(deed, given)
  strange = filter(
    (e) -> not member?(first(e), deed[:args]),
    map_entries(given)
  )
  if not is_empty(strange)
    raise(:bad_request, "#{deed[:name]} takes no #{first(first(strange))}")
  end
  reduce(
    fn(acc, a)
      v = get(given, a)
      if not string?(v) or v == ""
        raise(:bad_request, "#{deed[:name]} needs #{a}, as text")
      end
      assoc(acc, a, v)
    end,
    {},
    deed[:args]
  )
end

def noted(deed, known, caller, how)
  line = json_stringify({did: deed[:name], id: known["id"], by: caller, how:})
  write_stderr(unlines(["shoukai: #{line}"]))
end

@doc """
perform: a deed done by a caller, answered with a receipt. `does` is given the deed, its checked arguments and the caller's name. It raises `:refused` or `:not_found` when nothing was changed, and that reason is told; after any other failure the caller is told that nobody knows whether it was done. Every try of a caller who may is noted on stderr with their name. A caller who speaks for people says for whom: `person` is then an address, or `:nobody` when none was said, and `does`, the receipt and the note get both.

    d = {name: "run_pause", args: ["id"], callers: ["ana"]}
    raised(() -> perform((_d, _k, _c) -> nil, d, {"id" => "7"}, "bo")) #=> :forbidden
"""
def perform(does, deed, given, caller, person?)
  if caller.nil? or not member?(caller, deed[:callers])
    raise(:forbidden, "this caller may not do #{deed[:name]}")
  end
  if person == :nobody
    raise(
      :forbidden,
      "this caller acts for a person; name one in #{spoken_for}"
    )
  end
  who = if person.nil?
    caller
  else
    "#{caller}, naming #{person}"
  end
  known = told_with(deed, given)
  begin
    does(deed, known, who)
  rescue e
    if member?(e.kind, %i[refused not_found])
      noted(deed, known, who, "refused")
      raise(e.kind, e.message)
    end
    noted(deed, known, who, "unsure: #{to_s(e.kind)}")
    raise(
      :unsure,
      "it is not known whether this was done; look before you ask again"
    )
  end
  noted(deed, known, who, "done")
  {"action" => deed[:name], "id" => known["id"], "by" => who}
end

@doc """
spoken_for: the header in which a caller who speaks for people names the one who asks.

    spoken_for #=> "X-On-Behalf-Of"
"""
def spoken_for()
  "X-On-Behalf-Of"
end

@doc """
person_named: the person a caller names, as an address in small letters, or nil when it may not name them. `for_whom` holds whole addresses, or a domain with its `@`.

    person_named("Ana@x.io", ["@x.io"]) #=> "ana@x.io"
    person_named("ana@x.io.evil", ["@x.io"]) #=> nil
"""
def person_named(text, for_whom)
  said = downcase(text)
  parts = split(said, "@")
  plain = "abcdefghijklmnopqrstuvwxyz0123456789.-_+@"
  strange = filter((c) -> not contains?(plain, c), chars(said))
  if size(parts) != 2 or
      parts[0] == "" or
      size(chars(said)) > 254 or
      not is_empty(strange)
    nil
  elsif member?(said, for_whom) or member?("@#{parts[1]}", for_whom)
    said
  end
end

@doc """
callers_known: the callers a service gives a token to, checked: each has a name and a token of at least 20 characters, no two share either, and everyone a deed names is one of them. A caller with `speaks_for` acts only for the people that names.

    callers_known([], []) #=> []
"""
def callers_known(callers, served)
  names = map((c) -> c[:name], callers)
  tokens = map((c) -> c[:token], callers)
  short = filter((t) -> size(chars(t or "")) < 20, tokens)
  if not is_empty(short)
    raise(:bad_credential, "a caller's token is at least 20 characters")
  end
  if size(distinct(names)) != size(names) or
      size(distinct(tokens)) != size(tokens)
    raise(:bad_credential, "two callers share a name or a token")
  end
  lost = filter(
    (n) -> not member?(n, names),
    flat_map(served, (d) -> d[:callers])
  )
  if not is_empty(lost)
    raise(:bad_credential, "#{first(lost)} may act and has no token")
  end
  mute = filter((c) -> c[:speaks_for] == [], callers)
  if not is_empty(mute)
    raise(:bad_credential, "#{first(mute)[:name]} speaks for nobody")
  end
  callers
end

def yard()
  {
    name: "yard",
    version: 1,
    entities: {run: {key: :id, fields: {id: {type: :text}}}}
  }
end

def pause()
  {name: "pause", entity: :run, callers: ["ana"], says: "Pause a run."}
end

test "a declaration that cannot be served is refused by name"
  one = (d) -> raised(() -> deeds(yard, [d], []))
  assert one(assoc(pause, :entity, :ship)) == :bad_deed
  assert one(assoc(pause, :name, "list")) == :bad_deed
  assert one(assoc(pause, :callers, [])) == :bad_deed
  assert one(assoc(pause, :args, {"id" => "x"})) == :bad_deed
  assert raised(() -> deeds(yard, [pause, pause], [])) == :bad_deed
  assert raised(() -> deeds(yard, [pause], ["run_stop"])) == :bad_deed
  odd = {entities: {run: yard[:entities][:run], receipt: yard[:entities][:run]}}
  assert raised(() -> deeds(odd, [pause], ["run_pause"])) == :bad_deed
end

test "what an action is told is checked before anything is done"
  d = first(
    deeds(yard, [assoc(pause, :args, {"why" => "the reason"})], ["run_pause"])
  )
  assert told_with(d, {"id" => "7", "why" => "w"}) ==
    {"id" => "7", "why" => "w"}
  wrong = [
    {"id" => "7"},
    {"id" => "7", "why" => ""},
    {"id" => "7", "why" => 1},
    {"id" => "7", "why" => "w", "force" => "yes"}
  ]
  never = (_d, _k, _c) -> raise(:touched, "it was done")
  map(
    (g) -> assert raised(() -> perform(never, d, g, "ana")) == :bad_request,
    wrong
  )
end

test "a failure that may have changed something never reads as nothing done"
  d = first(deeds(yard, [pause], ["run_pause"]))
  told = fn(kind)
    begin
      perform(
        (_d, _k, _c) -> raise(kind, "the reason"),
        d,
        {"id" => "7"},
        "ana"
      )
    rescue e
      [e.kind, e.message]
    end
  end
  assert told(:refused) == [:refused, "the reason"]
  assert told(:not_found) == [:not_found, "the reason"]
  assert first(told(:net)) == :unsure
  assert not contains?(told(:net)[1], "the reason")
end

test "a caller who speaks for people acts for a named one, and both are told"
  d = first(deeds(yard, [pause], ["run_pause"]))
  seen = (_d, _k, who) -> raise(:refused, who)
  told = fn(person)
    begin
      perform(seen, d, {"id" => "7"}, "ana", person)
    rescue e
      [e.kind, e.message]
    end
  end
  assert told("eve@x.io") == [:refused, "ana, naming eve@x.io"]
  assert first(told(:nobody)) == :forbidden
  assert perform((_d, _k, _w) -> nil, d, {"id" => "7"}, "ana", "eve@x.io") ==
    {"action" => "run_pause", "id" => "7", "by" => "ana, naming eve@x.io"}
  map(
    (t) -> assert person_named(t, %w[@x.io bo@y.io]).nil?,
    ["", "@x.io", "a@b@x.io", "a b@x.io", "eve@y.io", "x.io"]
  )
  assert person_named("BO@y.io", ["bo@y.io"]) == "bo@y.io"
end

test "callers are told apart, and nobody may act without a token of their own"
  a = {name: "ana", token: "aaaaaaaaaaaaaaaaaaaaaaaa"}
  b = {name: "bo", token: "bbbbbbbbbbbbbbbbbbbbbbbb"}
  served = deeds(yard, [pause], ["run_pause"])
  assert size(callers_known([a, b], served)) == 2
  map(
    (cs) -> assert raised(() -> callers_known(cs, served)) == :bad_credential,
    [
      [b],
      [a, assoc(b, :name, "ana")],
      [a, assoc(b, :token, a[:token])],
      [assoc(a, :token, "short")],
      [assoc(a, :speaks_for, [])]
    ]
  )
end

test "receipt_name"
  assert receipt_name == "Receipt"
end
