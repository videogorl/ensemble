# Ensemble web app

Use Node 22.12+ and run `npm ci` in `web/`. Run `npm run dev` at `http://localhost:4173`.
Run `npm run build` to type-check and write `web/dist`, then `npm run preview` to serve it locally.
Run `npm test` with Node 22.18+ for the library's paging and address selection checks.

`createLibrary()` in `src/lib/library/index.ts` starts the library worker. The worker opens the
cached catalog, discovers Plex servers, and publishes rows through the library contract.
The worker owns the Codable hidden-media mutations and library flags, which sync through
`library.cloud`. Dates inside hidden mutations use Swift's 2001 epoch. Library flag timestamps use Unix seconds.

The browser needs `web/public/rules.wasm`. Build it from a scratch checkout on Bigmac with Swift
6.4.4, its wasm32 WASI SDK, and Binaryen 134 from `~/agent-builds/ensemble-pr126`. From the repository root:

```sh
wasm_dir=$(ssh bigmac 'mktemp -d ~/agent-builds/ensemble-pr126/web-library.XXXXXX')
rsync -aR web/Package.swift web/Sources/EnsembleWeb web/build-wasm.sh \
  Packages/EnsembleRules/Package.swift Packages/EnsembleRules/Sources \
  Packages/EnsembleDomain/Package.swift Packages/EnsembleDomain/Sources "bigmac:$wasm_dir/"
ssh bigmac "cd '$wasm_dir' && web/build-wasm.sh"
mkdir -p web/public
scp "bigmac:$wasm_dir/web/public/rules.wasm" web/public/rules.wasm
ssh bigmac "rm -r -- '$wasm_dir'"
```

For native comparison, run `swift run --package-path web -c release EnsembleWeb < input.json`.
Each request has a locale and one operation, such as `{"locale":"en","fold":"Beyoncé"}`.

## Hosting

`wrangler.jsonc` serves `dist` at `ensemble.videogorl.app`. Deploying needs Felicity's approval each time.
A new outside address must be added to the content security policy in `public/_headers`; `npm run dev` doesn't
apply that policy, so check with `npm run build && wrangler dev --port 4173`.

A release build reads `web/.env.production.local`, which Git ignores: `VITE_CLOUDKIT_API_TOKEN`,
`VITE_CLOUDKIT_CONTAINER=iCloud.com.videogorl.ensemble` and `VITE_CLOUDKIT_ENVIRONMENT=production`. The built page
contains that token, so it must be a web token limited to `https://ensemble.videogorl.app`.
