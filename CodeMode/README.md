# Code Mode OCaml runtime

`Sources/SwiftAgentCodeMode/Resources/toplevel.js` is an OCaml toplevel compiled to JavaScript with js_of_ocaml. The
`swift-agent-ocaml` runner loads it into a bare JavaScriptCore context to type-check and run Code Mode scripts. It is
generated from `ocaml/` and committed, so building the package never needs OCaml. `BUILDINFO` records the versions
and the checksum of the committed file.

Regenerate it after changing anything in `ocaml/`:

```sh
scripts/build-ocaml-toplevel.sh
```

The script keeps its opam root in `~/.cache/swift-agent/opam` (override with `OPAMROOT`), creates the pinned switch on
first use, and writes `toplevel.js` and `BUILDINFO`. Bump `ocamlProtocol` in `ocaml/portal_top.ml` and
`CodeRunnerProtocol.version` in Swift together when the functions the runner calls change.

- `ocaml/portal/`: the `Portal` module scripts call (`Portal.call`, `Portal.all`, `Portal.Args`). It is an unwrapped
  library because a module compiled inside the executable would be renamed `Dune__exe__Portal` and could not be exported.
  The name comes from Agent Portal, where Code Mode started; the same toplevel serves both.
- `ocaml/portal_top.ml`: the headless toplevel that defines `ocamlInit`, `ocamlCheck` and `ocamlExec`.
