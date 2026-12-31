@moduledoc """
shiyou (仕様): what shoukai keeps and what it owes. This is the one place to change first; `spec/check.b` holds it against the code.

    list?(owed) #=> true
"""

@doc """
promises: What shoukai keeps. Each `name` is the name of a test, and `says` is the promise in plain words.

    list?(promises) #=> true
"""
def promises()
  [
    {
      name: "a question's arguments are checked before any source sees them",
      says: "an argument a question does not take, a limit out of range and a missing id are refused before a source is asked"
    },
    {
      name: "what is asked for is a value and never SQL",
      says: "what a caller sends reaches Postgres only as a parameter"
    },
    {
      name: "a list reads every page, newest id first, and keeps to its filters and limit",
      says: "a cluster is read whole, page by page, and answered newest id first within the limit"
    },
    {
      name: "a source kept to one namespace answers for no other",
      says: "a cluster source kept to one namespace answers for no other"
    },
    {
      name: "an id cannot lead to another path of the API",
      says: "an id can only name an object, never another path of the API"
    },
    {
      name: "a column with no path and an entity with no shape are refused, not left empty",
      says: "what a source has no answer for is refused by name, never left empty"
    },
    {
      name: "a cluster that cannot be reached raises, and never answers empty",
      says: "a cluster that is away is an error, never an empty list"
    },
    {
      name: "a ledger that cannot be reached raises, and never answers empty",
      says: "a database that is away is an error, never an empty list"
    },
    {
      name: "a write is asked only through an action the model declares, by a caller it names",
      says: "a model may declare what can be changed and by whom, and nothing else can be changed"
    },
    {
      name: "an action that is not switched on is not on any surface",
      says: "every action is off until the service that serves it switches it on"
    },
    {
      name: "a failure that may have changed something never reads as nothing done",
      says: "a caller whose action failed is told whether nothing was changed or nobody knows"
    },
    {
      name: "a name sent with a request is not believed",
      says: "who acts is known by their token alone"
    },
    {
      name: "a caller speaks only for the people it may name, on every surface",
      says: "a caller who asks for people names one it may name, and the receipt and the note hold both"
    }
  ]
end

@doc """
owed: What shoukai wants and has not built, in building order: a `name` for the test that will hold it, what it `says`, and the names it comes `after`.

    list?(owed) #=> true
"""
def owed()
  []
end
