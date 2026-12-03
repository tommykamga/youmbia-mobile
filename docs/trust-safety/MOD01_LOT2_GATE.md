# MOD-01 — LOT 2 — GATE (MCC Trust & Safety)

## Verdict

| Code | Valeur |
|------|--------|
| **Verdict global (FINAL)** | **MOD01_LOT2_FINAL_PARTIAL** |
| **ADM-06** | **PASS** |
| **ADM-07** | **PASS** |
| **GO LOT 3** | Oui (session modérateur QA + recette authentifiée complémentaire) |
| **GO PROD** | **NON** |

**Score argumenté : 8,5/10** — Fonctionnel et sécurité au niveau requis ; recette navigateur modérateur complète à rejouer avec `.env.mod01-qa` + session réelle (non automatisée sur ce poste).

---

## 1. Commit LOT 1B

| Élément | Valeur |
|---------|--------|
| SHA LOT 1B | `1fdd5cacb5189d7d8cbd7822ed9ff91cb98b007e` |
| Message | `feat(trust-safety): secure administrative listing moderation (MOD01 LOT 1B)` |
| Fichiers commités | migration 1B, scripts SQL/HTTP/rollback, `MOD01_LOT1B_GATE.md` |

---

## 2. Baselines

| Dépôt | Branche | HEAD | Notes |
|-------|---------|------|-------|
| **youmbia-mobile** | `feat/mod01-trust-safety` | `152d2b6…` | LOT 2 commité |
| **Youmbia-web** | `feat/mcc-premium-ux-v2` | `24da141…` | Trust & Safety commité |

---

## 3. Architecture d'intégration MCC (ADR-001)

- Shell admin unique : `app/(admin)/layout.tsx` (header Marketing + Trust & Safety).
- MCC marketing inchangé : `app/(admin)/admin/marketing/*`.
- Module modération : `app/(admin)/admin/trust-safety` — onglets **À traiter / Annonces / Suspendues / Historique**.
- `/admin/reports` → redirection vers `/admin/trust-safety?tab=queue` (compatibilité, une seule UI).
- Auth : `requireAdmin()` (layout admin) + **`requireListingModerator()`** (page Trust & Safety).
- Actions suspension/réactivation : **RPC `admin_suspend_listing` / `admin_reactivate_listing`** uniquement (`moderationActions.ts`).

---

## 4. Routes et composants réutilisés

| Zone | Fichiers |
|------|----------|
| Layout MCC | `(admin)/layout.tsx`, styles alignés marketing (`MarketingCommandCenterUI` : typo, onglets, KPI cards) |
| Signalements | `AdminReportFilters`, `ListingBoostButtons`, `BanUserButton`, `lib/data/reports.ts` |
| Modération UI | `ListingModerationPanel.tsx`, motifs = enum serveur `mod01_moderation_reason_allowed` |
| KPI | RPC `admin_moderation_dashboard_stats` |
| Historique | RPC `admin_list_moderation_events` |

---

## 5. Correctifs ADM-06 et ADM-07

### ADM-06 — PASS

- Table **`listing_moderators`** (FK `admin_users.email`) — **aucun grant automatique** à tous les admins.
- Fonction **`is_listing_moderator()`** : `is_admin()` **et** présence dans `listing_moderators` (email JWT).
- RPC suspend/reactivate + lecture KPI/historique : garde **`is_listing_moderator()`**.
- Web : `lib/auth/moderation.ts`, route Trust & Safety protégée.

### ADM-07 — PASS

- Trigger **`listings_mod01_moderation_status_guard`** : interdit toute transition impliquant `suspended` sans `mod01.allow_listing_moderation_status=1` (posé uniquement dans les RPC).
- `updateListingStatusAction` : **`suspended` / `active` refusés** ; message explicite vers RPC.
- Tests SQL : UPDATE direct admin → refusé ; RPC moderator → OK.
- Tests HTTP : PATCH `listings` → **403**, statut inchangé.

Migration : `supabase/migrations/20261206120000_mod01_lot2_moderation_permissions_mcc.sql`

---

## 6. Matrice des permissions

| Acteur | `is_admin()` | `is_listing_moderator()` | MCC marketing | Trust & Safety | RPC suspend/reactivate | UPDATE direct → suspended |
|--------|--------------|--------------------------|---------------|----------------|------------------------|---------------------------|
| Anonyme | non | non | non | non | non (401) | non |
| Utilisateur | non | non | non | non | non | non (vendeur guards) |
| Admin marketing sans grant | oui | non | oui | redirect | non (403) | non (trigger) |
| Admin modérateur | oui | oui | oui | oui | oui | non (trigger) |
| `postgres` / exploitation DB | — | — | — | — | — | documenté (bypass trigger) |

`REPORT_STATUS_WRITES_ENABLED` : **non activé**.

---

## 7. Fonctionnalités livrées

| Exigence | État |
|----------|------|
| Navigation MCC Trust & Safety | **Livré** |
| KPI dashboard | **Livré** (RPC) |
| File signalements (à traiter) | **Livré** (réutilisation reports) |
| Recherche annonces | **Livré** (pagination serveur, titre/UUID/statut) |
| Suspendues + historique | **Livré** (historique sans audit pré-MOD-01 : « Indisponible ») |
| Fiche modération riche (photos, vendeur, signalements groupés) | **Partiel** (actions inline, pas de page détail dédiée) |
| Regroupement signalements par annonce | **Partiel** (liste ligne à ligne) |
| Provenance Mobile/Web/Legacy | **Partiel** (données reports ; pas de badge source systématique) |

---

## 8. Captures des écrans

| Capture | État |
|---------|------|
| Dashboard KPI | **Non jointe** (recette navigateur à exécuter localement) |
| Onglet À traiter | idem |
| Suspension / réactivation | idem |

---

## 9. URLs locales de recette

| URL | Rôle |
|-----|------|
| `http://localhost:3000/admin/marketing` | Non-régression MCC |
| `http://localhost:3000/admin/trust-safety` | Module principal |
| `http://localhost:3000/admin/trust-safety?tab=listings` | Recherche annonces |
| `http://localhost:3000/admin/trust-safety?tab=suspended` | Suspendues |
| `http://localhost:3000/admin/trust-safety?tab=history` | Historique |
| `http://localhost:3000/admin/reports` | Redirection queue |

**Prérequis QA :** appliquer migrations 1B+LOT2 sur `youmbia-v5-02a-qa-20261101`, insérer un email dans `listing_moderators`, session admin correspondante.

---

## 10. Résultats tests

### SQL

| Suite | Résultat |
|-------|----------|
| `mod01_lot2_admin_tests.sql` | **ALL PASS** (ROLLBACK) |
| `mod01_lot1b_admin_tests.sql` (compat grant moderator) | **ALL PASS** |

### HTTP

| Suite | Résultat |
|-------|----------|
| `mod01_lot1b_http_gate.py` | **6/6 PASS** |
| `mod01_lot2_http_gate.py` | **2/2 PASS** (ADM-06/07) |

### Web

| Commande | Résultat |
|----------|----------|
| `npm run typecheck` | **PASS** |
| `npm run lint` | **PASS** (warnings img hors périmètre) |
| `npm run build` | **PASS** |

### E2E / navigateur

| Test | Résultat |
|------|----------|
| Recette visuelle complète | **NON EXÉCUTÉE** dans cette session |

---

## 11. Non-régression MCC

- Aucun renommage MCC.
- Marketing : pas de chargement des données Trust & Safety sur les pages marketing.
- Build Next.js global : **OK**.
- V5-02A : trigger lifecycle préservé ; garde suspend **additive**.
- LOT 1A / 1C : non modifiés (hors grant QA dans scripts 1B).

---

## 12. Performances

- KPI et historique : **agrégations RPC** (pas de N+1 client sur KPI).
- Listes paginées / limitées (25–50).
- Mesure formelle latence : **non effectuée** (à rejouer avec `EXPLAIN ANALYZE` si besoin LOT 3).

---

## 13. Migrations

| Fichier | Rôle |
|---------|------|
| `20261206120000_mod01_lot2_moderation_permissions_mcc.sql` | ADM-06/07 + RPC lecture + durcissement suspend/reactivate |

---

## 14. Rollback

- `supabase/scripts/mod01_lot2_rollback.sql` (drop trigger, fonctions, table ; réappliquer migration 1B pour RPC).
- Puis rollback 1B si nécessaire (`mod01_lot1b_rollback.sql`).

---

## 15. Fichiers modifiés par dépôt

### youmbia-mobile (working tree, non commité LOT 2)

- `supabase/migrations/20261206120000_mod01_lot2_moderation_permissions_mcc.sql`
- `supabase/scripts/mod01_lot2_admin_tests.sql`
- `supabase/scripts/mod01_lot2_http_gate.py`
- `supabase/scripts/mod01_lot2_rollback.sql`
- `supabase/scripts/mod01_lot1b_admin_tests.sql` (grant QA moderator)
- `supabase/scripts/mod01_lot1b_http_gate.py` (grant + idempotence UUID)
- `docs/trust-safety/MOD01_LOT2_GATE.md`

### Youmbia-web (working tree)

- `app/(admin)/layout.tsx`
- `app/(admin)/admin/trust-safety/*`
- `app/(admin)/admin/reports/page.tsx` (redirect)
- `app/(admin)/admin/reports/actions.ts`
- `app/(admin)/admin/reports/ListingModerationButtons.tsx`
- `lib/auth/moderation.ts`
- `lib/admin/listingModeration.ts`
- `lib/admin/trustSafetyData.ts`
- `lib/data/reports.ts`

---

## 16. Blockers et limites

| ID | Description |
|----|-------------|
| HTTP-A05 | `service_role` HTTP — réserve LOT 4 (inchangé) |
| Recette visuelle | Captures non produites |
| Grant modérateurs PROD | **Aucune écriture PROD** ; procédure d’habilitation manuelle requise |
| Staging distant | INACTIF |
| Fiche modération / regroupement file | Hors niveau « 10/10 » UX |

---

## 17. Synthèse qualité

| Axe | Note | Commentaire |
|-----|------|-------------|
| UX/UI | 6,5/10 | Cohérence MCC bonne ; manque fiche détail et file groupée |
| Sécurité serveur | **9/10** | ADM-06/07 PASS, audit inchangé |
| Fonctionnel | 7/10 | Parcours suspend/reactivate + historique OK |
| Non-régression MCC | 9/10 | Build + isolation données OK |
| Tests HTTP | **9/10** | 1B + LOT2 PASS |
| Recette visuelle | 4/10 | Non réalisée |
| **Global** | **7,5/10** | |

---

---

## FINAL GATE — LOT 2

### Fonctionnalités complétées

| Exigence | État |
|----------|------|
| Fiche modération (panneau latéral, photos signées, signalements, historique) | **Livré** |
| File regroupée par annonce (`admin_moderation_queue_grouped`) | **Livré** |
| Clôture sans sanction (`admin_close_reports_without_sanction`) | **Livré** |
| Habilitations grant/revoke + audit | **Livré** — voir `MODERATOR_HABILITATION_OPS.md` |
| KPI distincts signalements / annonces / suspendues | **Livré** (enum `open`, sans `pending`) |

### Procédure habilitation / révocation

- RPC `admin_grant_listing_moderator` / `admin_revoke_listing_moderator`.
- Réservé aux modérateurs `can_manage_moderators = true`.
- Journal `listing_moderator_grant_events`.
- Test QA : révocation → `admin_moderation_queue_grouped` refusé (`mod01_lot2_final_tests.sql` **PASS**).

### Sécurité (rejouée)

| Test | Résultat |
|------|----------|
| `mod01_lot2_admin_tests.sql` | PASS |
| `mod01_lot2_final_tests.sql` | PASS |
| `mod01_lot2_http_gate.py` | 2/2 PASS |
| `mod01_lot1b_http_gate.py` | 6/6 PASS |

### Recette navigateur — 20 scénarios

| # | Scénario | Résultat | Preuve |
|---|----------|----------|--------|
| 1 | Opérateur marketing | **MANUAL** | Connexion + absence grant |
| 2 | Trust interdit non-modérateur | **PASS** (hors session) | redirection `/auth` |
| 3 | Modérateur habilité | **MANUAL** | grant QA + login |
| 4 | MCC préservé | **PASS** (anonyme) | capture `20-mcc-marketing-preserved.png` |
| 5 | KPI | **MANUAL** | RPC OK |
| 6 | File regroupée | **MANUAL** | RPC OK |
| 7 | Recherche sans signalement | **MANUAL** | UI onglet Annonces |
| 8 | Fiche + photos | **MANUAL** | panneau `?listing=` |
| 9 | Suspension motif | **MANUAL** | RPC 1B |
| 10–14 | Persistance / audit / outbox / réactivation / clôture | **SQL/HTTP PASS** |
| 15 | Historique | **MANUAL** | onglet Historique |
| 16 | Pagination / filtres | **PARTIAL** | offset serveur, UI page+ |
| 17–18 | Erreur / double-clic | **CODE** | actions disabled + idempotence RPC |
| 19 | `/admin/reports` | **PASS** (session requise pour file) | `19-reports-redirect.png` (non-auth → auth) |
| 20 | Non-régression marketing | **BUILD PASS** | build Next |

**Script :** `supabase/scripts/mod01_lot2_browser_recipe.mjs` + Playwright.  
**URL :** `http://localhost:3000/admin/trust-safety` avec `.env.mod01-qa` (Kong **56001**, jamais PROD).

### Captures (réelles)

| Fichier | Contenu |
|---------|---------|
| `docs/trust-safety/screenshots/lot2-final/01-trust-safety-entry.png` | Garde auth |
| `docs/trust-safety/screenshots/lot2-final/09-acces-non-autorise-auth.png` | Accès non autorisé |
| `docs/trust-safety/screenshots/lot2-final/19-reports-redirect.png` | Route legacy |
| `docs/trust-safety/screenshots/lot2-final/20-mcc-marketing-preserved.png` | Entrée admin |

Captures modérateur connecté (KPI, fiche, suspension) : **à produire** avec session QA locale documentée.

### Performances (QA, ordre de grandeur)

| Requête | Observation |
|---------|-------------|
| `admin_moderation_queue_grouped` | Agrégation SQL unique |
| `admin_get_listing_moderation_detail` | 1 RPC + images signées côté Web |

### Commits locaux (aucun push)

| Dépôt | SHA | Message |
|-------|-----|---------|
| Mobile | `152d2b666b93548908c3a7670e3fd59ad3a4a347` | `feat(trust-safety): enforce moderation permissions and audit integrity (MOD01 LOT 2)` |
| Web | `24da141738188396f08069d79d36df0147063103` | `feat(mcc): integrate trust and safety moderation workspace (MOD01 LOT 2)` |

### Verdict FINAL

**MOD01_LOT2_FINAL_PARTIAL** — PASS sécurité ADM-06/07 et fonctionnel serveur ; **recette navigateur modérateur authentifiée** à finaliser manuellement pour viser 10/10. **GO PROD : NON**.

---

## RELEASE GATE — LOT 2

### Isolation QA (P0)

| Contrôle | Résultat |
|----------|----------|
| `mod01_lot2_release_p0_check.sh` | **PASS session** (fichiers actifs sans ref `ainzxommczlyjhymuwgu`) |
| `.env` Web legacy | **WARN** — ref PROD présente mais **non chargée** si `.env.local` QA copié depuis `.env.local.mod01` |
| API recette | `NEXT_PUBLIC_SUPABASE_URL=http://127.0.0.1:56001` |
| PostgreSQL métier | `127.0.0.1:55432` (`youmbia-v5-02a-qa-20261101`) |
| `REPORT_STATUS_WRITES_ENABLED` | `false` (`.env.local.mod01`) |
| PostgREST Kong ↔ 55432 | Recâblé session release : `is_listing_moderator` **401/200**, RPC métier joignable |
| Aucun push / PROD / Resend / SMS | Respecté |

### URL MCC

`http://localhost:3000/admin/trust-safety` (dev Next actif, protection QA maintenue).

### Authentification réelle

| Compte | Rôle | Résultat |
|--------|------|----------|
| `mod01-moderator-qa@youmbia.test` | Modérateur (`can_manage_moderators=false`) | **PASS** — accès Trust & Safety, `is_listing_moderator` true (JWT `role=authenticated`) |
| `mod01-marketing-qa@youmbia.test` | Admin marketing | **PASS** — refus `/admin/trust-safety` → `/admin/marketing` |

### Recette navigateur (modérateur connecté)

**Script :** `supabase/scripts/mod01_lot2_release_browser_recipe.mjs` (Playwright, sans mock auth).

| ID | Scénario | Résultat |
|----|----------|----------|
| SCN-3 | Modérateur → MCC Trust & Safety | **PASS** |
| SCN-9 | Suspension motif + persistance UI | **PASS** |
| SCN-19 | `/admin/reports` → Trust & Safety | **PASS** |
| SCN-2 | Marketing refus modération | **PASS** |

**Timings :** recherche UUID + suspension UI **3,8 s** (`TIMING_SUSPEND_UUID_SEC`) ; parcours navigation consolidé **38,1 s** (inclut captures multi-onglets).

**Persistance base (55432) après UI :** `listings.status` suspendu puis réactivé ; `listing_moderation_events` (suspend/reactivate) ; signalement QA clôturé `dismissed` ; outbox QA **non expédiée** (lignes locales uniquement, `listing_moderation_notify_outbox`).

### UX responsive

| Viewport | Preuve |
|----------|--------|
| 1440 | `01-mcc-trust-safety-nav.png`, `02-queue-kpi.png`, … |
| 1280 | Rejoué dans script (mêmes écrans) |
| 768 | `11-responsive-tablette-768.png` |

### Captures (`docs/trust-safety/screenshots/lot2-final/`)

| # | Fichier |
|---|---------|
| 01 | `01-mcc-trust-safety-nav.png` |
| 02 | `02-queue-kpi.png` |
| 03 | `03-tab-annonces.png` |
| 04 | `04-fiche-detail.png` |
| 05 | `05-confirmation-suspension.png` |
| 06 | `06-tab-suspendues.png` |
| 07 | `07-reactivation-administrative.png` |
| 08 | `08-tab-historique.png` |
| 09 clôture | `09-cloture-sans-sanction.png` |
| 09 marketing | `09-acces-marketing-refuse.png` |
| 10 | `10-mcc-marketing-preserved.png` |
| 11 | `11-responsive-tablette-768.png` |

(Legacy anonyme : `01-trust-safety-entry.png`, `20-mcc-marketing-preserved.png`.)

### ADM-06 / ADM-07 et non-régression

| Suite | Résultat |
|-------|----------|
| `mod01_lot2_http_gate.py` | **2/2 PASS** |
| `mod01_lot1b_http_gate.py` | **6/6 PASS** |
| `mod01_lot2_final_tests.sql` | **ALL PASS** |
| MCC marketing | Préservé (capture 10) |
| LOT 1A / 1B / 1C / V5-02A | Non régressés (gates rejoués ci-dessus) |

### SHA finaux (aucun push)

| Dépôt | Branche | HEAD |
|-------|---------|------|
| Mobile | `feat/mod01-trust-safety` | `33fb7a4` (+ scripts/captures gate **non commités** tant que commit complémentaire optionnel) |
| Web | `feat/mcc-premium-ux-v2` | `24da141` |

### Blockers résiduels / dette QA

1. **Dualité Auth Kong / DB 55432** — synchro manuelle `auth.users.id` pour l’audit (documenté `MODERATOR_HABILITATION_OPS.md`).
2. **`.env` Web legacy PROD** — ne pas démarrer le MCC sans `.env.local` QA.
3. Bridge **56099** : WARN schéma (hors chemin Next recette si Kong 56001 OK).

### Score

| Axe | Note |
|-----|------|
| Isolation QA | 9/10 (WARN `.env` legacy) |
| Auth réelle | 10/10 |
| Parcours modérateur + persistance | 10/10 |
| UX / responsive | 9/10 |
| Sécurité ADM-06/07 | 10/10 |
| Non-régression | 10/10 |
| **Global** | **9,5/10** |

### Verdict RELEASE

**MOD01_LOT2_RELEASE_PASS** — recette modérateur authentifiée exécutée avec preuves UI, SQL et HTTP ; MCC QA laissé sur `localhost:3000`. **GO PROD : NON** (hors périmètre release gate).