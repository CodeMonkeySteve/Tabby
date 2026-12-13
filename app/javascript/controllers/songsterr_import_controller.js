import { Controller } from "@hotwired/stimulus"
import { fetchParts, readExport } from "lib/songsterr_export"

// Imports the Songsterr song sent by the bookmarklet in the page's URL fragment: downloads its parts, then posts it, going to the
// song's page to show the import's progress
export default class extends Controller {
  static targets = ['status', 'message', 'error', 'instructions']
  static values = { url: String }

  connect() {
    const { hash } = location
    if (!hash) return

    // so reloading the page doesn't import the song again
    history.replaceState(history.state, '', location.pathname + location.search)
    this.import(hash)
  }

  async import(hash) {
    try {
      const songExport = readExport(hash)
      if (!songExport) return

      const { current, videoPoints } = songExport
      const name = [current.artist, current.title].filter(Boolean).join(' - ')
      this.show(`Downloading ${name} from Songsterr…`)
      const parts = await fetchParts(songExport)

      this.show(`Importing ${name}…`)
      const response = await fetch(this.urlValue, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]')?.content,
        },
        body: JSON.stringify({ current, videoPoints, parts }),
      })
      if (response.status !== 201) throw new Error((await response.text()) || `HTTP ${response.status}`)
      window.Turbo.visit(response.headers.get('Location'))
    } catch (error) {
      this.statusTarget.hidden = true
      this.errorTarget.textContent = `Can't import the song: ${error.message}`
      this.errorTarget.hidden = false
      this.instructionsTarget.hidden = false
    }
  }

  show(message) {
    this.instructionsTarget.hidden = true
    this.errorTarget.hidden = true
    this.statusTarget.hidden = false
    this.messageTarget.textContent = message
  }
}
