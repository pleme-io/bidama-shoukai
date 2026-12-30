# bidama-shoukai

shoukai (照会): an inquiry — every way to ask for what a model keeps, rendered from the model: REST, GraphQL, MCP, the command line and their documents

shoukai (照会): a blue bidama: an inquiry — every way to ask for what a model keeps, rendered from the model: REST, GraphQL, MCP, the command line and their documents

## Use

In a project's Bluefile:

```
source("bidama-shoukai", "github:pleme-io/bidama-shoukai", "bidamas")
```

Then run `blue lock .` and load it from a `.b` file:

```
use("shoukai", ...)
```

## Develop

```
nix flake check
BLUE_PATH=bidamas blue test bidamas/shoukai/shoukai.b
```

`nix flake update blue` takes a new blue.

## Regenerate

The locks and the catalogue are generated, never edited:

```
blue lock . bidamas/*/ spec/shiyou
nix flake lock
nix run .#regen
```

`bidamas/`, `heni/`, `spec/`, `gen/test-beside.baseline`, `Bluefile.lock` and `flake.lock` belong to this repository; every other file is rendered by repo-forge from this repository's `(defrepo bidama-shoukai ...)` row in pleme-io/repo-forge `repos.lisp`; `repo-forge check --catalog repos.lisp --only bidama-shoukai` says where it drifted.

## History

Split from pleme-io/blue's `bidamas/shoukai` with its history.
