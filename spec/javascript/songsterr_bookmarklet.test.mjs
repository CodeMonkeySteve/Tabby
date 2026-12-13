import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { afterEach, beforeEach, test } from 'node:test'
import bookmarklet from '../../lib/songsterr/bookmarklet.js'
import { readExport } from 'lib/songsterr_export'

const APP_URL = 'https://tabby.example/s/songsterr'
const PAGE_URL = 'https://www.songsterr.com/a/wsa/tabby-practice-etude-bass-tab-s1001'
const POINTS_URL = '/api/video-points/1001/2002/list'

const fixture = name => readFileSync(new URL(`../fixtures/songsterr/${name}`, import.meta.url), 'utf8')
const state = fixture('page.html').match(/<script id="state" type="application\/json">(.*)<\/script>/)[1]
const current = JSON.parse(state).meta.current
const videoPoints = JSON.parse(fixture('video_points.json'))

const json = body => ({ ok: true, json: async () => body, text: async () => body })
const pageDocument = state => ({
  getElementById: id => (id === 'state' ? { textContent: state } : null),
  querySelector: () => ({ href: 'https://d111111abcdef8.cloudfront.net/' }),
})

let alerts, opened, fetched, cached
const globals = {}

function stub(name, value) {
  if (!(name in globals)) globals[name] = Object.getOwnPropertyDescriptor(globalThis, name)
  Object.defineProperty(globalThis, name, { value, configurable: true, writable: true })
}

beforeEach(() => {
  alerts = []
  opened = []
  fetched = []
  cached = { [POINTS_URL]: json(videoPoints) }
  stub('location', new URL(PAGE_URL))
  stub('document', pageDocument(state))
  stub('alert', message => alerts.push(message))
  stub('open', url => opened.push(url) && {})
  stub('caches', { match: async url => cached[url] })
  stub('fetch', async url => {
    fetched.push(url)
    return url === POINTS_URL ? json(videoPoints) : json(`<script id="state">${state}</script>`)
  })
})

afterEach(() => {
  for (const [name, descriptor] of Object.entries(globals)) {
    if (descriptor) Object.defineProperty(globalThis, name, descriptor)
    else delete globalThis[name]
    delete globals[name]
  }
})

const sent = () => readExport(new URL(opened[0]).hash)

test("opens Tabby with the page's song, its video points from the player's cache, and its CDN host", async () => {
  videoPoints[0].points[1] = 2.5000000001
  await bookmarklet(APP_URL)

  assert.equal(opened.length, 1)
  assert.ok(opened[0].startsWith(`${APP_URL}#songsterr=`))
  const songExport = sent()
  assert.deepEqual(songExport.current, current)
  assert.equal(songExport.cdnHost, 'd111111abcdef8.cloudfront.net')
  assert.deepEqual(songExport.videoPoints.map(video => video.id), [3001, 3002, 3004])
  assert.deepEqual(Object.keys(songExport.videoPoints[0]), ['id', 'points'])
  assert.deepEqual(songExport.videoPoints[0].points.slice(0, 2), [0, 2.5])
  assert.deepEqual(fetched, [])
  assert.deepEqual(alerts, [])
})

test("fetches the video points when they aren't cached, and navigates when the popup is blocked", async () => {
  cached = {}
  stub('open', () => null)
  await bookmarklet(APP_URL)

  assert.deepEqual(fetched, [POINTS_URL])
  assert.ok(location.href.startsWith(`${APP_URL}#songsterr=`))
})

test("re-reads the page when its embedded state is of the song first loaded, before navigating to this one", async () => {
  stub('document', pageDocument(JSON.stringify({ meta: { current: { ...current, songId: 1 } } })))
  stub('DOMParser', class { parseFromString = html => pageDocument(html.match(/>(.*)</)[1]) })
  await bookmarklet(APP_URL)

  assert.deepEqual(fetched, [PAGE_URL])
  assert.equal(sent().current.songId, 1001)
})

test("sends the song without video points when they can't be fetched", async () => {
  cached = {}
  stub('fetch', async () => ({ ok: false }))
  stub('document', pageDocument(state))
  await bookmarklet(APP_URL)
  assert.deepEqual(sent().videoPoints, [])
})

test("explains where to click it, off a Songsterr song page, or when the page can't be read", async () => {
  stub('location', new URL('https://tabby.example/s/songsterr'))
  await bookmarklet(APP_URL)
  stub('location', new URL('https://www.songsterr.com/a/wsa/tabby-tabs'))
  await bookmarklet(APP_URL)
  stub('location', new URL(PAGE_URL))
  stub('document', pageDocument('<oops>'))
  stub('fetch', async () => json('<html></html>'))
  stub('DOMParser', class { parseFromString = () => pageDocument('') })
  await bookmarklet(APP_URL)

  assert.deepEqual(alerts, [
    "Tabby: open a song's tab on songsterr.com, then click this bookmark",
    "Tabby: open a song's tab on songsterr.com, then click this bookmark",
    "Tabby: can't read this tab, refresh the page and try again",
  ])
  assert.deepEqual(opened, [])
})
