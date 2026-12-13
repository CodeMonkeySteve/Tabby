// Runs on a Songsterr song page, as a bookmarklet the user clicks there (see BookmarkletsHelper), handing Tabby the song's
// metadata and video sync points in a URL fragment, which never reaches a server.  Tabby's page then downloads the song's parts
// from Songsterr's CDN.  It's minified from its source, so it must be self-contained: no imports or outside references.
export default function (appUrl) {
  const fail = message => alert(`Tabby: ${message}`)
  const songId = Number(location.pathname.match(/-s\d+/g)?.at(-1).slice(2))
  const readCurrent = doc => {
    try {
      return JSON.parse(doc.getElementById('state').textContent).meta.current
    } catch {}
  }

  if (!/(^|\.)songsterr\.com$/.test(location.hostname) || !songId) {
    fail("open a song's tab on songsterr.com, then click this bookmark")
    return
  }

  // Songsterr is a single-page app, whose embedded state can describe the first song loaded rather than the one in the address bar
  const current = readCurrent(document)
  const song = current?.songId === songId ? Promise.resolve(current) :
    fetch(location.href).then(response => response.text()).then(html => readCurrent(new DOMParser().parseFromString(html, 'text/html')))

  return song.then(async current => {
    if (current?.songId !== songId) throw Error()

    // the player's service worker usually has these cached
    const url = `/api/video-points/${songId}/${current.revisionId}/list`
    const response = await globalThis.caches?.match(url) || await fetch(url)
    const videoPoints = response.ok ? (await response.json()).map(({ id, points }) => ({ id, points: points.map(point => Math.round(point * 1000) / 1000) })) : []
    const cdnHost = document.querySelector('link[rel=dns-prefetch][href*=".cloudfront.net"]')?.href.split('/')[2]

    const json = new TextEncoder().encode(JSON.stringify({ current, videoPoints, cdnHost }))
    const base64 = btoa(Array.from(json, byte => String.fromCharCode(byte)).join('')).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
    const target = `${appUrl}#songsterr=${base64}`
    // navigates instead if the popup is blocked
    open(target, 'tabby') || (location.href = target)
  }).catch(() => fail("can't read this tab, refresh the page and try again"))
}
