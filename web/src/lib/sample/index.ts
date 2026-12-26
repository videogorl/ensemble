import type { Services } from '../contract'
import { buildCatalog } from './catalog'
import { SampleCloud } from './cloud'
import { SampleLibrary } from './library'
import { SamplePlayer } from './player'
import { currentScenario } from './scenario'

export function createSampleServices(): Services {
  const scenario = currentScenario()
  const library = new SampleLibrary(buildCatalog(), scenario)
  return { library, player: new SamplePlayer(id => library.trackRadio(id)), cloud: new SampleCloud(library, scenario) }
}
