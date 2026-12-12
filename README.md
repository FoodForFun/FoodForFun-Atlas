# FoodForFun Atlas

We are not building another food media platform.

We are building a new way to understand humanity through food.

> Through food, understand people. Through people, understand the world.

## Our Vision

FoodForFun Atlas is building a global food knowledge network powered by AI.

We believe food is one of the best ways to understand humanity.

Every dish tells the story of a place, its people, its history, and its culture.

Our mission is to preserve culinary knowledge, connect people across cultures, and help everyone discover that we have far more in common than we imagine.

---

## Our Principles

- 🌍 Food connects humanity.
- 📖 Every dish has a story.
- 🤝 Respect every culture.
- 🔍 Stay curious.
- ❤️ Share knowledge, not stereotypes.

---

## Project Status

🚧 This project is currently under active design and development.

## Local environment setup

Copy `.env.example` to `.env.local` for local development and configure the two
public Supabase variables. The site URL is optional locally and should be the
canonical HTTPS origin when Auth email flows are enabled in a deployed
environment:

```text
NEXT_PUBLIC_SUPABASE_URL
NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY
NEXT_PUBLIC_SITE_URL
```

Never commit `.env.local` or use a service-role or administrative credential for public Story access.

## Validation

Install exactly the dependency versions recorded in `package-lock.json`, then
run the application checks:

```bash
npm ci
npm audit --audit-level=high
npm run lint
npm test
npm run build
```

Database changes also require an isolated local Postgres start and the pgTAP
suite:

```bash
npx --no-install supabase db start
npx --no-install supabase test db
npx --no-install supabase stop --no-backup
```

GitHub Actions runs these application and database checks independently for
every Pull Request and every push to `main`. The workflow uses safe build-only
placeholders and local Docker services; it has read-only repository permission
and no Production credentials or remote Supabase access.

## Public Atlas

The server-rendered homepage presents a bounded selection of published Stories and entry points derived from their Place and Theme relationships. Global navigation connects the homepage with the paginated `/stories` archive, the published-content directories at `/places` and `/themes`, and the linkable public search at `/search?q=...`.

`/stories/[slug]` displays one publicly readable Story with its related Places, active Themes, and public Source metadata. Place and Theme detail pages connect visitors back to related published Stories. Search covers Story titles and summaries, Place names, and Theme names, with bounded groups for each public record type. These read-only queries select only the fields needed by each page and rely on database Row Level Security and column grants to exclude drafts, future publications, inactive Themes, Source transcripts, and internal Source fields.

The public application still has no database writes. Phase A database
authorization and RPC privilege remediation are applied in Production. Phase B
adds invite-only Supabase email/password authentication and a minimal `/admin`
shell that requires an active database membership. Phase B.5 adds member-only TOTP enrollment,
challenge, and MFA status routes for optional second-factor verification. Phase C adds the reviewed Story Editor application layer on the
existing protected Phase A RPCs: member-only list/create/edit/preview,
optimistic concurrency, role-aware workflow transitions, and confirmed
Publisher publication and recovery actions. It does not add user
management, direct table writes, image uploads, or the Source/Place/Theme
editors. Phase D adds member-only Source list/create/edit routes with separate
public-safe metadata and private transcript/rights forms, duplicate warnings,
independent lock versions, and Publisher confirmation for Sources connected
to published or scheduled Stories. Phase E adds protected Story connections to
existing Sources, Places, and Themes with per-relationship concurrency and
Publisher confirmation for published changes. Phase F adds a protected
Theme list/create/edit workspace,
role-aware read-only access, duplicate warnings, optimistic concurrency, and
Publisher confirmation before inactive Themes return to public discovery.
Phase G adds a protected Place list/create/edit workspace with hierarchy checks,
duplicate warnings, optimistic concurrency, and explicit public location
precision controls. Phase H adds the public About page with editorial methods,
source transparency, privacy boundaries, human review of AI-assisted work, and
a safe correction path. Phase I adds a bounded public sitemap, explicit crawler
boundaries, and `noindex` handling for arbitrary Search results.
Phase J adds canonical URLs and factual Open Graph/Twitter metadata across the
public Atlas, with real Story publication data and safe optional cover images.
Phase K adds bounded, explainable Related Stories selected through shared public
Place and Theme relationships.
Phase L adds a database-enforced public coordinate boundary. [Map V1](docs/26_Map_V1.md)
uses MapLibre shop markers linked directly to Stories while preserving approved
public location precision. Phase M adds reproducible application and isolated database
validation in GitHub Actions.

Publisher MFA is now optional. See [the current policy](docs/27_Optional_Publisher_MFA.md)
for password-only access, retained safeguards, and database deployment requirements.

## Project Documentation

- [Contribution Guide](CONTRIBUTING.md)
- [Vision](docs/01_Vision.md)
- [MVP Scope](docs/02_MVP_Scope.md)
- [Data Model](docs/03_Data_Model.md)
- [Admin Workflow](docs/04_Admin_Workflow.md)
- [Approved Admin and Authentication Architecture](docs/09_Admin_Authentication_Architecture.md)
- [Phase A Authorization and Data Safety](docs/10_Phase_A_Authorization_Data_Safety.md)
- [Phase B Authentication and Admin Shell](docs/11_Phase_B_Authentication_Admin_Shell.md)
- [Phase B.5 Publisher MFA](docs/12_Phase_B5_Publisher_MFA.md)
- [Phase C Story Editor MVP](docs/13_Phase_C_Story_Editor.md)
- [Phase D Source Editor MVP](docs/14_Phase_D_Source_Editor.md)
- [Phase E Story Relationships MVP](docs/15_Phase_E_Story_Relationships.md)
- [Phase F Theme Editor MVP](docs/16_Phase_F_Theme_Editor.md)
- [Phase G Place Editor MVP](docs/17_Phase_G_Place_Editor.md)
- [Phase H Public About](docs/18_Phase_H_Public_About.md)
- [Phase I Basic SEO](docs/19_Phase_I_Basic_SEO.md)
- [Phase J Canonical and Social Metadata](docs/20_Phase_J_Social_Metadata.md)
- [Phase K Related Stories](docs/21_Phase_K_Related_Stories.md)
- [Phase L Privacy-Preserving Public Map](docs/22_Phase_L_Public_Map.md)
- [Phase M Continuous Integration](docs/23_Phase_M_Continuous_Integration.md)
- [Story 发布使用说明（中文）](docs/24_Story_Publishing_Guide.zh-CN.md)
- [Atlas 一键发布与多地区视频源（中文）](docs/26_Atlas_Publishing.zh-CN.md)
- [Frontend Structure](docs/05_Frontend_Structure.md)
- [MVP Roadmap](docs/06_MVP_Roadmap.md)
- [Deployment](docs/07_Deployment.md)
- [Environment Testing](docs/08_Environment_Testing.md)

Version: 0.1
