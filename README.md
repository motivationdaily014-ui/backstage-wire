# Backstage Wire

One page with the latest stories from your podcast, creator, streaming, advertising and media-business newsletters. Every headline links to the original.

- `sources.json`: the list of newsletters. To add one, copy a line and change the name, beat (`cat`) and feed `url`.
- `build.ps1`: fetches every feed and writes `site/index.html`.
- `template.html`: the page design.
- `.github/workflows/update.yml`: rebuilds and republishes the site every 3 hours on GitHub, for free.

## Run it on this PC

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
```

Then open `site\index.html`.

## Put it online (free, one time)

1. Create a free account at github.com.
2. Create a new **public** repository, for example `backstage-wire`.
3. On the repo page, choose **Add file > Upload files** and drag in everything in this folder, including the `.github` folder. (`site` can be left out.) Commit. If the `.github` folder doesn't upload, choose **Add file > Create new file**, type `.github/workflows/update.yml` as the name, and paste in that file's contents.
4. Go to **Settings > Pages**. Under **Source**, pick **GitHub Actions**.
5. Go to **Actions > Update Backstage Wire > Run workflow**.
6. A few minutes later the site is live at `https://YOUR-NAME.github.io/backstage-wire/`. It updates itself every 3 hours.

## Password lock

In the repo: **Settings > Secrets and variables > Actions > New repository secret**. Name it `SITE_PASSWORD` and set your password as the value. The next update encrypts the page with it. To change the password, edit the secret. To remove the lock, delete the secret.

## Email-only newsletters (Bloomberg Soundbite)

1. Go to kill-the-newsletter.com and create a feed named "Soundbite". It gives you an email address and a feed (Atom) URL.
2. In Gmail: Settings > See all settings > Forwarding and POP/IMAP > Add a forwarding address. Use the Kill the Newsletter email address. Gmail sends that address a confirmation email; open the feed URL in your browser to find it and click the confirmation link.
3. Open a Soundbite email, note the From address, and create a Gmail filter: From = that address > Forward it to the Kill the Newsletter address.
4. Add a repository secret named `SOUNDBITE_FEED` with the feed URL as the value. Keep it out of `sources.json`: the repo is public, and anyone with that URL can read the forwarded emails.
