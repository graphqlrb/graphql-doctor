# Landing page

Static HTML with compiled Tailwind CSS. No client-side JavaScript or external fonts.

## Local preview

From this directory:

```sh
npm ci
npm run build
python3 -m http.server 8000 --directory public
```

Open http://localhost:8000. Re-run `npm run build` after changing HTML or CSS.

## Publishing

In the repository's **Settings → Pages → Build and deployment**, select **GitHub Actions** as the source. Once the changes are merged into `main`, the Pages workflow builds and deploys `site/public` to https://graphqlrb.github.io/graphql-doctor/. It can also be run manually. Pull requests build the site without deploying it.

Only `public` is published; the build configuration and dependencies stay private to the build. The generated `public/styles.css` is ignored by Git and rebuilt in CI.
