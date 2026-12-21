#!/bin/sh
# Regenerates Sources/SwiftAgentCodeMode/Resources/toplevel.js, the OCaml toplevel the Code Mode runner loads, from
# CodeMode/ocaml. Needs opam (brew install opam). The opam root lives outside the repository; the first run creates a
# pinned switch, which takes a few minutes.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd)
export OPAMROOT="${OPAMROOT:-$HOME/.cache/swift-agent/opam}" OPAMYES=1 OPAMNOENVNOTICE=1
switch="${OPAM_SWITCH:-swift-agent-codemode}"
ocaml_version=5.4.0 jsoo_version=6.5.0 yojson_version=3.0.0
output="$repo/Sources/SwiftAgentCodeMode/Resources/toplevel.js"

[ -d "$OPAMROOT" ] || opam init --bare --disable-sandboxing -n
opam switch list --short | grep -qx "$switch" || opam switch create "$switch" "ocaml-base-compiler.$ocaml_version"
opam install --switch "$switch" dune "js_of_ocaml.$jsoo_version" "js_of_ocaml-toplevel.$jsoo_version" "yojson.$yojson_version"

cd "$repo/CodeMode/ocaml"
opam exec --switch "$switch" -- dune build ./toplevel.js
cp -f _build/default/toplevel.js "$output"
chmod 644 "$output"
{
  echo "ocaml $(opam exec --switch "$switch" -- ocamlfind ocamlc -version 2>/dev/null || echo $ocaml_version)"
  echo "js_of_ocaml $(opam exec --switch "$switch" -- js_of_ocaml --version)"
  echo "yojson $yojson_version"
  echo "sha256 $(shasum -a 256 "$output" | cut -d' ' -f1)"
} > ../BUILDINFO
ls -l "$output"
