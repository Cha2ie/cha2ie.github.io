# Compitel website

The website for Compitel, a UK healthcare IT consultancy specialising in SystmOne.
It is plain HTML, CSS and JavaScript, with no build step.

## Structure

- `index.html`, `about.html`, `contact.html`: main pages
- `clinical-systems.html`, `reporting-suite.html`, `ai-automation.html`, `calendar-integration.html`: solutions pages
- `training*.html`, `training-styles.css`, `training-script.js`: training hub (under development)
- `styles.css`: shared styles; see `style-guide.md` for colours and usage
- `lib/`: images and videos, with client logos in `lib/logos/` and policy documents in `lib/Docs/`
- `og-compitel.png`: preview image shown when a page is shared

## Previewing locally

Run `python3 -m http.server` in this folder and open http://localhost:8000.

## Publishing

Pushing to `main` publishes the site to https://cha2ie.github.io through GitHub Pages.
File names are case-sensitive there, so links must match them exactly.
