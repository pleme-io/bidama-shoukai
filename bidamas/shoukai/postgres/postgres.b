@moduledoc """
shoukai/postgres — a source over Postgres: a question of a model becomes one SELECT, and every connection it opens can only read.

    source({entities: {}}, nil).nil? #=> false
"""

use("kyohi", [:raised])
use("retsu", %i[is_empty size])
use("shoukai/toi", %i[asked columns question])

@doc """
quoted: a name of the model as SQL writes it.

    quoted(:run) #=> "\"run\""
"""
def quoted(name)
  "\"#{replace(to_s(name), "\"", "\"\"")}\""
end

def column_out(c)
  if c[1] == :timestamp
    "to_char(#{quoted(c[0])} AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.MS\"Z\"') AS #{quoted(c[0])}"
  elsif c[1] == :decimal
    "#{quoted(c[0])}::text AS #{quoted(c[0])}"
  else
    quoted(c[0])
  end
end

@doc """
statement: a question and its checked arguments as `{sql:, params:}`. Names come from the model and every value is a parameter.
"""
def statement(model, q, known)
  e = get(model[:entities], q[:entity])
  key = quoted(e[:key])
  picked = join(map(column_out, columns(model, q[:entity])), ", ")
  from = "SELECT #{picked} FROM #{quoted(q[:entity])}"
  if q[:verb] == :get
    {sql: "#{from} WHERE #{key} = $1", params: [known["id"]]}
  else
    named = filter((a) -> a != "limit" and not get(known, a).nil?, q[:args])
    tests = map(
      fn(i)
        a = named[i]
        if a == "before"
          "#{key} < $#{i + 1}"
        else
          "#{quoted(a)} = $#{i + 1}"
        end
      end,
      range(size(named))
    )
    where = if is_empty(tests)
      ""
    else
      " WHERE #{join(tests, " AND ")}"
    end
    {
      sql: "#{from}#{where} ORDER BY #{key} DESC LIMIT #{known["limit"]}",
      params: map((a) -> get(known, a), named)
    }
  end
end

@doc """
source: a model's tables as a source, through `read`, a function from SQL and its parameters to rows.
"""
def source(model, read)
  fn(q, known)
    s = statement(model, q, known)
    read(s[:sql], s[:params])
  end
end

@doc """
reader: a `read` over a Postgres address: each question on a connection of its own that can only read.
"""
def reader(url)
  fn(sql, params)
    c = pg_connect(url)
    ended(
      () -> pg_close(c),
      fn()
        pg_execute(c, "SET default_transaction_read_only = on")
        pg_query(c, sql, params)[:rows]
      end
    )
  end
end

def ended(close, work)
  work()
ensure
  close()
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
          money: {type: :decimal, null: true},
          began_at: {type: :timestamp, null: false}
        },
        indexes: [[:day]]
      }
    }
  }
end

test "what is asked for is a value and never SQL"
  evil = "x'; DROP TABLE run; --"
  q = question(shop, :run, :list)
  s = statement(
    shop,
    q,
    asked(q, {"day" => evil, "before" => "r9", "limit" => "5"})
  )
  assert s[:params] == [evil, "r9"]
  assert not contains?(s[:sql], "DROP")
  assert ends_with?(s[:sql], "ORDER BY \"id\" DESC LIMIT 5")
  assert contains?(s[:sql], "\"money\"::text")
end

test "one row is asked for by its key, and a list without filters has none"
  one = question(shop, :run, :get)
  s = statement(shop, one, asked(one, {"id" => 7}))
  assert ends_with?(s[:sql], "WHERE \"id\" = $1")
  assert s[:params] == ["7"]
  many = question(shop, :run, :list)
  assert not contains?(statement(shop, many, asked(many, {}))[:sql], "WHERE")
end

test "the source hands the statement to its reader"
  many = question(shop, :run, :list)
  echo = source(shop, (sql, params) -> [{"sql" => sql, "n" => size(params)}])
  out = echo(many, asked(many, {"day" => "d"}))
  assert out[0]["n"] == 1
  assert contains?(out[0]["sql"], "\"day\" = $1")
end

test "a connection is closed after its answer and after its failure"
  close = () -> raise(:closed, "closed")
  assert raised(() -> ended(close, () -> 1)) == :closed
  assert raised(() -> ended(close, () -> raise(:net, "x"))) == :closed
  assert ended(() -> nil, () -> 7) == 7
end

test "a ledger that cannot be reached raises, and never answers empty", {
  kind: :integration,
  allow: [:network]
}
  read = reader("postgres://127.0.0.1:1/postgres")
  assert not raised(() -> read("SELECT 1", [])).nil?
end
