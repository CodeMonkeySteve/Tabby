import assert from 'node:assert/strict'
import { test } from 'node:test'
import { DEFAULT_CDN_HOST, ExportError, fetchParts, partUrl, readExport } from 'lib/songsterr_export'

const current = {
  songId: 1001, revisionId: 2002, image: 'v4-1-1-PracticeEtude', title: 'Practice Etude', artist: 'Tabby',
  tracks: [{ partId: 0, title: 'Guitar' }, { partId: 1, title: 'Bass' }],
}
const encode = data => btoa(String.fromCharCode(...new TextEncoder().encode(JSON.stringify(data))))
  .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
const hash = data => `#songsterr=${encode(data)}`

test('reads the export in a hash, with a valid CDN host', () => {
  const videoPoints = [{ id: 3001, points: [0, 2.5] }]
  assert.deepEqual(readExport(hash({ current, videoPoints, cdnHost: 'd111111abcdef8.cloudfront.net' })),
                   { current, videoPoints, cdnHost: 'd111111abcdef8.cloudfront.net' })
  assert.deepEqual(readExport(hash({ current: { ...current, title: 'Étude ♫' }, cdnHost: 'evil.example/x' })),
                   { current: { ...current, title: 'Étude ♫' }, videoPoints: [], cdnHost: DEFAULT_CDN_HOST })
  assert.equal(readExport(''), null)
  assert.equal(readExport('#other=1'), null)
})

test("rejects exports that can't be decoded, or whose CDN URL parts are invalid", () => {
  assert.throws(() => readExport('#songsterr=!!!'), ExportError)
  for (const invalid of [
    {}, { current: null }, { current: { ...current, songId: '1001' } }, { current: { ...current, revisionId: 0 } },
    { current: { ...current, image: '..' } }, { current: { ...current, image: 'a/b' } }, { current: { ...current, tracks: [] } },
    { current: { ...current, tracks: [{ partId: -1 }] } }, { current: { ...current, tracks: [{ partId: '0/../x' }] } },
  ]) {
    assert.throws(() => readExport(hash(invalid)), /invalid/, JSON.stringify(invalid))
  }
})

test("downloads the tracks' parts from the CDN in track order", async () => {
  const songExport = readExport(hash({ current }))
  assert.equal(partUrl(songExport, current.tracks[1]),
               `https://${DEFAULT_CDN_HOST}/1001/2002/v4-1-1-PracticeEtude/1.json`)

  const fetch = async url => ({ ok: true, json: async () => ({ url }) })
  assert.deepEqual((await fetchParts(songExport, fetch)).map(part => part.url.split('/').at(-1)), ['0.json', '1.json'])

  const failing = async url => (url.endsWith('1.json') ? { ok: false, status: 403 } : fetch(url))
  await assert.rejects(fetchParts(songExport, failing), /Can't download the Bass track \(HTTP 403\)/)
})
