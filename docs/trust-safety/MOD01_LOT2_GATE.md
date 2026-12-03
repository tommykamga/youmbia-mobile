# MOD-01 — LOT 2 — GATE (MCC Trust & Safety)

## Verdict

| Code | Valeur |
|------|--------|
| **Verdict global** | **MOD01_LOT2_PARTIAL** |
| **ADM-06** | **PASS** |
| **ADM-07** | **PASS** |
| **GO LOT 3** | Oui (après recette visuelle + grant modérateurs ciblés hors QA) |
| **GO PROD** | **NON** |

**Score argumenté : 7,5/10** — Sécurité serveur et intégration MCC structurelle solides ; réserves UX (fiche détaillée, regroupement file, captures) et grant modérateurs à opérer hors QA.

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
| **youmbia-mobile** | `feat/mod01-trust-safety` | `1fdd5ca…` | LOT 2 **non commité** (migration + scripts + gate) |
| **Youmbia-web** | `feat/mcc-premium-ux-v2` | `36e3203…` | Trust & Safety dans working tree |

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

## STOP LOT 2

- Aucun commit LOT 2 créé (conformément au mandat).
- Prochaine étape recommandée : recette locale + grants modérateurs + fiche annonce LOT 2.7 complète.