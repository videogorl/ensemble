import { sign } from 'node:crypto'
import { setTimeout as delay } from 'node:timers/promises'
import { pathToFileURL } from 'node:url'

const app = '6759577769'
const workflow = 'F15D6286-174A-454B-B64C-C3D23ABCBF6E'
const apple = 'https://api.appstoreconnect.apple.com/v1/'
const github = 'https://api.github.com/repos/videogorl/ensemble/'

function token() {
  const { ASC_KEY_ID: kid, ASC_ISSUER_ID: iss, ASC_PRIVATE_KEY: key } = process.env
  const iat = Math.floor(Date.now() / 1000)
  const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url')
  const message = encode({ alg: 'ES256', kid, typ: 'JWT' }) + '.' +
    encode({ iss, iat, exp: iat + 600, aud: 'appstoreconnect-v1' })
  const signature = sign('sha256', Buffer.from(message), { key, dsaEncoding: 'ieee-p1363' })
  return message + '.' + signature.toString('base64url')
}

async function request(base, path, body, accepted = []) {
  const url = new URL(path, base)
  if (!url.href.startsWith(base)) throw Error('Unexpected API URL')
  const response = await fetch(url, {
    method: body ? 'POST' : 'GET',
    headers: {
      Authorization: 'Bearer ' + (base === apple ? token() : process.env.GH_TOKEN),
      'Content-Type': 'application/json',
    },
    redirect: 'error',
    signal: AbortSignal.timeout(30000),
    body: JSON.stringify(body),
  })
  if (accepted.includes(response.status)) return null
  if (!response.ok) throw Error(`${url.pathname} returned ${response.status}`)
  return response.status === 204 ? null : response.json()
}

async function* rows(path) {
  while (path) {
    const page = await request(apple, path)
    yield* page.data
    path = page.links.next
  }
}

async function findRun(sha) {
  for await (const run of rows(`ciWorkflows/${workflow}/buildRuns?sort=-number&limit=100`)) {
    if (run.attributes.sourceCommit?.commitSha === sha) return run
  }
}

async function ensureTag(sha) {
  const tag = 'tags/testflight-' + sha
  const read = () => request(github, 'git/ref/' + tag, undefined, [404])
  if (!await read()) {
    await request(github, 'git/refs', { ref: 'refs/' + tag, sha }, [422])
  }
  if ((await read())?.object.sha !== sha) throw Error('Missing or mismatched TestFlight tag')
}

async function archiveSet(runID) {
  const { data: links } = await request(apple, `ciBuildRuns/${runID}/builds`)
  const ids = links.map(build => build.id)
  if (ids.length < 3) return
  const { data, included } = await request(apple,
    `builds?filter[app]=${app}&filter[id]=${ids.join(',')}&include=preReleaseVersion`)
  const builds = new Map()
  for (const build of data) {
    if (!ids.includes(build.id)) throw Error('Unexpected build for run ' + runID)
    const { processingState, expired, buildAudienceType } = build.attributes
    if (expired || ['FAILED', 'INVALID'].includes(processingState) || buildAudienceType === 'INTERNAL_ONLY')
      throw Error('Unusable TestFlight build ' + build.id)
    if (processingState !== 'VALID' || buildAudienceType !== 'APP_STORE_ELIGIBLE' || expired !== false) return
    const version = build.relationships.preReleaseVersion.data
    const platform = included.find(v => v.type === version.type && v.id === version.id)?.attributes.platform
    if (builds.has(platform)) throw Error('Ambiguous archive for ' + platform)
    builds.set(platform, build)
  }
  const platforms = ['IOS', 'MAC_OS', 'TV_OS']
  if (platforms.every(p => builds.has(p))) return platforms.map(p => builds.get(p))
}

async function groupIDs() {
  const groups = new Map()
  for await (const { id, attributes } of rows('betaGroups?filter[app]=' + app)) {
    if (groups.has(attributes.name)) throw Error('Duplicate TestFlight group')
    groups.set(attributes.name, { id, internal: attributes.isInternalGroup })
  }
  return ['INTERNAL Nightly', 'Alpha Testers', 'Beta Testers'].map(name => {
    const group = groups.get(name)
    if (group?.internal !== (name === 'INTERNAL Nightly')) throw Error('Check group ' + name)
    return group.id
  })
}

async function assigned(build) {
  const ids = new Set()
  for await (const group of rows('betaGroups?filter[builds]=' + build.id)) ids.add(group.id)
  return ids
}

export async function promote(branch, sha, pause = () => delay(30000)) {
  if (!['alpha', 'beta'].includes(branch) || !/^[a-f0-9]{40}$/.test(sha)) throw Error('Invalid release ref')
  const current = async () => (await request(github, 'git/ref/heads/' + branch)).object.sha === sha
  if (!await current()) return console.log('Superseded by a newer push')
  const [nightly, alpha, beta] = await groupIDs()
  let run = await findRun(sha)
  if (!run) await ensureTag(sha)
  for (let attempt = 0; attempt < 110; attempt++) {
    if (attempt) await pause()
    if (!await current()) return console.log('Superseded by a newer push')
    run ??= await findRun(sha)
    if (!run) continue
    if (run.attributes.executionProgress !== 'COMPLETE') {
      run = (await request(apple, 'ciBuildRuns/' + run.id)).data
      if (run.attributes.executionProgress !== 'COMPLETE') continue
    }
    if (run.attributes.sourceCommit.commitSha !== sha || run.attributes.completionStatus !== 'SUCCEEDED')
      throw Error('Check Xcode Cloud run ' + run.id + ' and rebuild the same tag if needed')
    const builds = await archiveSet(run.id)
    if (!builds) continue
    const groups = await Promise.all(builds.map(assigned))
    if (!groups.every(ids => ids.has(nightly) && ids.has(alpha))) continue
    if (branch === 'beta' && groups.some(ids => !ids.has(beta))) {
      for (const [index, build] of builds.entries()) {
        if (groups[index].has(beta)) continue
        if (!await current()) return console.log('Superseded by a newer push')
        await request(apple, `builds/${build.id}/relationships/betaGroups`, { data: [{ type: 'betaGroups', id: beta }] })
      }
      continue
    }
    return console.log(`Verified ${branch} groups for Xcode Cloud run ${run.attributes.number} (${sha})`)
  }
  throw Error('Timed out waiting for Xcode Cloud archives and TestFlight assignments. Inspect the run before retrying.')
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  await promote(process.env.GITHUB_REF_NAME, process.env.GITHUB_SHA)
}
