# BACKSTAGE

A minimal [Backstage](https://backstage.io) demo: one Scaffolder template that creates a
Python app repository on GitHub and registers it in the catalog, and the files needed to
sign in to a local Backstage with GitHub.

> **Status: legacy.** This is the standalone demo from 2025-08 (local `create-app`, SQLite in
> memory, GitHub sign-in). The labs run their own developer portal (sthings-backstage) with
> ZITADEL sign-in and many more templates -- see [`../zitadel/`](../zitadel/README.md) for the
> identity side.

| Folder | Content |
|---|---|
| [`templates/python-app/`](./templates/python-app/template.yaml) | Scaffolder template *Create Python App* |
| [`gh-auth/`](./gh-auth/README.md) | GitHub sign-in: `app-config.yaml`, frontend `App.tsx`, backend `index.ts`, a sample `User` entity |

## PREREQUISITES

- Node.js (LTS) and `yarn`, to scaffold a Backstage app with `npx @backstage/create-app`
- a GitHub OAuth app (homepage `http://localhost:3000`, callback
  `http://localhost:7007/api/auth/github/handler/frame`) -- its ID/secret as
  `AUTH_GITHUB_CLIENT_ID` / `AUTH_GITHUB_CLIENT_SECRET`
- a GitHub token for the integration (`GITHUB_TOKEN`), able to create repositories

## TEMPLATE: `templates/python-app`

`template.yaml` (`python-app-template`) asks for repository location, app name, description
and visibility, then runs three steps:

| Step | Action | What it does |
|---|---|---|
| `fetch-base` | `fetch:template` | renders [`skeleton/`](./templates/python-app/skeleton) with name, description, repo URL |
| `publish` | `publish:github` | creates the repository (asks for the user's GitHub token: `repo`, `workflow` scopes) |
| `register` | `catalog:register` | registers the new repo's `catalog-info.yaml` |

The skeleton contains a small Flask app (`app.py`, `requirements.txt`), a `catalog-info.yaml`
(`Component`, TechDocs `dir:.`), MkDocs docs (`mkdocs.yml`, `docs/index.md`) and a GitHub
workflow that lints the code with a Dagger Python module (see [`../dagger/`](../dagger/README.md)).

## GITHUB SIGN-IN: `gh-auth`

[`gh-auth/README.md`](./gh-auth/README.md) walks through it; the files are the result:

- `app-config.yaml` -- `auth.providers.github` with resolver `usernameMatchingUserEntityName`,
  GitHub integration, catalog location for the user file
- `index.ts` -- backend with `plugin-auth-backend-module-github-provider` (plus scaffolder,
  techdocs, catalog)
- `App.tsx` -- `SignInPage` with the GitHub provider (`githubAuthApiRef`)
- `user.yaml` -- a `User` entity whose name matches the GitHub login

## DEPLOY (LOCAL)

```bash
npx @backstage/create-app        # scaffold an app, then copy the gh-auth files into it
cd <app>
yarn --cwd packages/backend add @backstage/plugin-auth-backend-module-github-provider
export AUTH_GITHUB_CLIENT_ID=... AUTH_GITHUB_CLIENT_SECRET=... GITHUB_TOKEN=...
yarn dev
```

Register the template: *Create* -> *Register existing component* ->
URL of `backstage/templates/python-app/template.yaml` in this repo.

## VERIFY

- `http://localhost:3000` redirects to the GitHub sign-in and lands in the catalog
- *Create* lists *Create Python App*; a run ends with links to the new repo and its catalog entry

## CLEANUP

Stop `yarn dev`; delete the created test repositories on GitHub and the OAuth app.
