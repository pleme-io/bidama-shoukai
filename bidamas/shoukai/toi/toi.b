@moduledoc """
shoukai/toi (問い, a question) — the questions a model answers, and what each may be asked with. Every surface and every source of `shoukai` reads them here.

    map((q) -> q[:name], inquiries({entities: {run: {key: :id, fields: {id: {type: :text}}}}})) #=> ["run_get", "run_list"]
"""

use("kyohi", [:raised])
use("retsu", %i[find_first first flat_map is_empty size])

@doc """
most: the most rows one answer holds.

    most #=> 500
"""
def most()
  500
end

@doc """
columns: an entity's columns as `[name, type]`: its fields, then `<relation>_id` for each thing it belongs to.

    columns({entities: {a: {key: :id, fields: {id: {type: :text}}, relations: {b: :b}}, b: {key: :id, fields: {id: {type: :text}}}}}, :a) #=> [["id", :text], ["b_id", :text]]
"""
def columns(model, entity)
  e = get(model[:entities], entity)
  append(
    map((f) -> [to_s(first(f)), f[1][:type]], map_entries(e[:fields])),
    map(
      fn(r)
        other = get(model[:entities], r[1])
        ["#{to_s(first(r))}_id", get(other[:fields], other[:key])[:type]]
      end,
      map_entries(e[:relations] or {})
    )
  )
end

def words_of(e)
  reduce(
    (acc, f) -> assoc(acc, to_s(first(f)), f[1][:one_of]),
    {},
    filter((f) -> size(f[1][:one_of] or []) > 0, map_entries(e[:fields]))
  )
end

def filters_of(e)
  single = filter((i) -> size(i) == 1, e[:indexes] or [])
  append(
    map((i) -> to_s(first(i)), single),
    map((r) -> "#{to_s(first(r))}_id", map_entries(e[:relations] or {}))
  )
end

@doc """
many: what more than one of an entity is called: its `many`, or its name with an s.

    many("run", {}) #=> "runs"
    many("policy", {many: "policies"}) #=> "policies"
"""
def many(name, e)
  e[:many] or "#{name}s"
end

@doc """
inquiries: the questions a model answers. A get takes the key. A list takes its filters, `limit` (50, at most 500) and `before`, the key to go on from; the newest key comes first.

    inquiries({entities: {}}) #=> []
"""
def inquiries(model)
  flat_map(
    map_entries(model[:entities]),
    fn(pair)
      name = to_s(first(pair))
      all = many(name, pair[1])
      [
        {
          name: "#{name}_get",
          entity: first(pair),
          verb: :get,
          path: "/#{all}/:id",
          args: ["id"],
          says: "One #{name}, by its id."
        },
        {
          name: "#{name}_list",
          entity: first(pair),
          verb: :list,
          path: "/#{all}",
          args: append(filters_of(pair[1]), %w[before limit]),
          words: words_of(pair[1]),
          says: "The #{all} kept, the newest id first."
        }
      ]
    end
  )
end

def limit_of(given)
  n = if given.nil?
    50
  elsif integer?(given)
    given
  else
    to_int(given)
  end
  if n.nil? or n < 1 or n > most
    raise(:bad_request, "limit is a whole number from 1 to #{most}")
  end
  n
end

@doc """
asked: the arguments a question takes, checked: those left out are dropped, a list always has its limit as a whole number, and a get has its id. An argument the question does not take is refused.

    raised(() -> asked({name: "x", args: []}, {"y" => 1})) #=> :bad_request
"""
def asked(q, given)
  strange = filter((e) -> not member?(first(e), q[:args]), map_entries(given))
  if not is_empty(strange)
    raise(:bad_request, "#{q[:name]} takes no #{first(first(strange))}")
  end
  kept = reduce(
    fn(acc, a)
      v = get(given, a)
      if v.nil? or a == "limit"
        acc
      else
        words = get(q[:words] or {}, a)
        if not words.nil? and not member?(to_s(v), words)
          raise(:bad_request, "#{a} is one of #{join(words, ", ")}")
        end
        assoc(acc, a, to_s(v))
      end
    end,
    {},
    q[:args]
  )
  if q[:verb] == :get
    if kept["id"].nil?
      raise(:bad_request, "#{q[:name]} needs an id")
    end
    kept
  else
    assoc(kept, "limit", limit_of(given["limit"]))
  end
end

@doc """
question: the question of a model about an entity, by its verb, `:get` or `:list`.

    question({entities: {}}, :run, :get) #=> nil
"""
def question(model, entity, verb)
  find_first((q) -> q[:entity] == entity and q[:verb] == verb, inquiries(model))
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

test "a question's arguments are checked before any source sees them"
  q = question(shop, :run, :list)
  assert asked(q, {"day" => "d", "before" => nil, "limit" => "5"}) ==
    {"day" => "d", "limit" => 5}
  assert asked(q, {}) == {"limit" => 50}
  assert limit_of(7) == 7
  assert limit_of(nil) == 50
  assert raised(() -> limit_of("many")) == :bad_request
  assert raised(() -> asked(q, {"limit" => "5; DROP"})) == :bad_request
  assert raised(() -> asked(q, {"limit" => 501})) == :bad_request
  assert raised(() -> asked(q, {"limit" => 0})) == :bad_request
  assert raised(() -> asked(q, {"evil" => "1"})) == :bad_request
  one = question(shop, :run, :get)
  assert raised(() -> asked(one, {})) == :bad_request
  assert asked(one, {"id" => 7}) == {"id" => "7"}
end

test "a filter of a closed set takes only its words, so a slip is no empty answer"
  field = {type: :text, one_of: %w[Ready Failed]}
  m = {
    entities: {
      run: {
        key: :id,
        fields: {id: {type: :text}, phase: field},
        indexes: [[:phase]]
      }
    }
  }
  q = question(m, :run, :list)
  assert asked(q, {"phase" => "Failed"})["phase"] == "Failed"
  assert raised(() -> asked(q, {"phase" => "failed"})) == :bad_request
end
