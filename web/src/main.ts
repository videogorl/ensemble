import { mount } from 'svelte'
import App from './App.svelte'
import { createSampleServices } from './lib/sample'

const services = createSampleServices()

mount(App, { target: document.getElementById('app')!, props: { services } })
