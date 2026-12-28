# Releasing Onaz

The library, `onaz` and `abigen` share the version in the root
[VERSION](../VERSION) file.

1. Set `VERSION` to `MAJOR.MINOR.PATCH`, without a `v`. A prerelease adds
   `alpha`, `beta`, `pre` or `canary`, for example `1.1.0-beta.2`.
2. Write the user-visible changes since the previous tag in
   `docs/changelog/<version>.md`.
3. For a stable release, change the tag in the `git clone` commands of the
   [README](../README.md) and the
   [website quickstart](content/pages/quickstart.yaml). Then run `just docs-gen`.
4. Run `git fetch --tags`, `just check-version`, `just check` and `just test`.
   Do not build the tools locally: GitHub does that in step 6.
5. Commit and push. Then push the matching tag:

   ```sh
   git tag v0.1.0
   git push origin v0.1.0
   ```

6. GitHub builds both tools for Linux and Windows and creates a draft release.
   Review the notes, archives and checksums, then publish it.
7. Publishing the release also deploys <https://onaz.naz.ovh> from that tag,
   through [website.yml](../.github/workflows/website.yml).

## Deploying the website by hand

```sh
cd docs/website
pnpm install
pnpm deploy
```

This regenerates all docs data, builds and checks the site, then deploys it with
Cloudflare's `cf` tool. Sign in once with `pnpm cf auth login`. To look at the
result first, run `just docs-build`, then `pnpm preview` in `docs/website`.

The Cloudflare settings are in
[cloudflare.config.ts](website/cloudflare.config.ts). The GitHub workflow uses
the `CLOUDFLARE_API_TOKEN` repository secret instead of a sign-in, and can also
be started by hand from the Actions tab.
