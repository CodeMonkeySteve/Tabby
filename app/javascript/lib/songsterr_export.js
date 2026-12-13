// Reads the Songsterr song sent by the bookmarklet (lib/songsterr/bookmarklet.js) in a URL fragment, and downloads its tracks'
// parts from Songsterr's CDN, in the user's browser, as Tabby's server never requests Songsterr.  Anyone can craft a fragment, so
// what's interpolated into CDN URLs is checked strictly.
export const HASH_KEY = 'songsterr'
export const DEFAULT_CDN_HOST = 'dqsljvtekg760.cloudfront.net'

const CDN_HOST = /^[a-z0-9]+\.cloudfront\.net$/
// some images are dotted (e.g. "ta.tos2w0.n0000000000.Hvx…"), but never with empty segments, so never "." or ".."
const IMAGE = /^(?=.{1,100}$)[\w-]+(\.[\w-]+)*$/
const MAX_TRACKS = 100

export class ExportError extends Error {}

const positiveInteger = value => Number.isSafeInteger(value) && value > 0
const validPartId = value => Number.isSafeInteger(value) && value >= 0 && value <= 1000

export function decodeBase64Url(value) {
  const binary = atob(value.replace(/-/g, '+').replace(/_/g, '/'))
  return new TextDecoder().decode(Uint8Array.from(binary, char => char.charCodeAt(0)))
}

// The export in a location's hash: the song page's metadata (`current`), its videos' sync points, and its CDN host; or null if
// there's none
export function readExport(hash) {
  const encoded = new URLSearchParams(hash.replace(/^#/, '')).get(HASH_KEY)
  if (!encoded) return null

  let data
  try {
    data = JSON.parse(decodeBase64Url(encoded))
  } catch {
    throw new ExportError("Can't read the song sent from Songsterr")
  }
  const { current, videoPoints, cdnHost } = data ?? {}
  const { songId, revisionId, image, tracks } = current ?? {}
  if (!positiveInteger(songId) || !positiveInteger(revisionId) || !IMAGE.test(image) || !Array.isArray(tracks) ||
      tracks.length === 0 || tracks.length > MAX_TRACKS || !tracks.every(track => validPartId(track?.partId))) {
    throw new ExportError("The song sent from Songsterr is invalid")
  }
  return {
    current,
    videoPoints: Array.isArray(videoPoints) ? videoPoints : [],
    cdnHost: CDN_HOST.test(cdnHost) ? cdnHost : DEFAULT_CDN_HOST,
  }
}

export const partUrl = ({ current: { songId, revisionId, image }, cdnHost }, { partId }) =>
  `https://${cdnHost}/${songId}/${revisionId}/${image}/${partId}.json`

// The export's tracks' parts, in its tracks' order
export function fetchParts(songExport, fetch = globalThis.fetch) {
  return Promise.all(songExport.current.tracks.map(async track => {
    const response = await fetch(partUrl(songExport, track))
    if (!response.ok) throw new ExportError(`Can't download the ${track.title || 'untitled'} track (HTTP ${response.status})`)
    return response.json()
  }))
}
