# Ensemble browser probe

Use Node 22.12+ and `npm ci` in `web/`. Run `npm run dev` at `http://localhost:4173`.
Run `npm run build` to type-check and write `web/dist`, then `npm run preview` to serve it locally.

Build Wasm with `web/build-wasm.sh` in a scratch checkout on Bigmac. It uses Swift 6.4.4,
the wasm32 WASI SDK and Binaryen 134 from `~/agent-builds/ensemble-pr126`.
Copy the generated `web/public/rules.wasm` back before running Vite.

To rebuild from the repository root with Bigmac's existing toolchain:

```sh
probe_dir=$(ssh bigmac 'mktemp -d ~/agent-builds/ensemble-pr126/web-probe.XXXXXX')
rsync -aR web/Package.swift web/Sources web/build-wasm.sh \
  Packages/EnsembleRules/Package.swift Packages/EnsembleRules/Sources \
  Packages/EnsembleDomain/Package.swift Packages/EnsembleDomain/Sources "bigmac:$probe_dir/"
ssh bigmac "cd '$probe_dir' && web/build-wasm.sh"
mkdir -p web/public
scp "bigmac:$probe_dir/web/public/rules.wasm" web/public/rules.wasm
ssh bigmac "rm -r '$probe_dir'"
```

For the native JSON comparison, run `swift run --package-path web -c release RulesProbe < input.json`.
