# MOD-01 — LOT 1B — Gate actions administratives (serveur)

**Date :** 2026-12-03  
**Branche :** `feat/mod01-trust-safety`  
**HEAD baseline :** `452c9267872b12e796e457d683f1141154d9b0f5` (LOT 1C)  
**Périmètre :** développement et tests **locaux** — **aucun commit** (validation avant commit), **aucun push**, **aucune écriture PROD**.

---

## 1. Baseline Git

| Commit | Rôle |
|--------|------|
| `a95db18` | LOT 1A |
| `d8de2ff` | ADR-001 |
| `452c926` | LOT 1C |
| **Working tree** | LOT 1B (migration + scripts, non commités) |

---

## 2. Existant réutilisé (1B.1)

| Mécanisme | Usage LOT 1B |
|-----------|----------------|
| `public.is_admin()` | Autorisation admin (`admin_users` + email JWT) — **inchangé** |
| `guard_listing_lifecycle_owner` (V5-02A) | Admin traverse les transitions ; vendeur **ne peut pas** `suspended → active` (MOD-07) |
| `listings_admin_all` (RLS) | **Conserve** la mise à jour directe Web `updateListingStatusAction` (legacy) |
| `public.reports` + LOT 1C | Liaison optionnelle `p_report_ids` — **sans** clôture globale des signalements |
| `marketing_campaign_control_audit` | Modèle **append-only** + trigger immutabilité repris pour `listing_moderation_events` |
| `lifecycle_email_outbox` | **Non réutilisé** (couplage marketing) → outbox dédiée T&S |

**Web inchangé :** `Youmbia-web/app/(admin)/admin/reports/actions.ts` — `updateListingStatusAction` → `listings.update({ status })` sans motif ni audit MOD-01.

---

## 3. Architecture retenue

1. **`listing_moderation_events`** — journal append-only (RLS : aucun accès API rôle applicatif).
2. **`listing_moderation_notify_outbox`** — préparation LOT 3 (`pending`, pas d’envoi).
3. **RPC `admin_suspend_listing`** / **`admin_reactivate_listing`** — chemin cible LOT 2 / MCC.
4. **`SECURITY DEFINER`** sur les RPC — **justifié** : écriture audit + outbox sans exposer SELECT aux rôles JWT ; garde **`auth.uid()` + `is_admin()`** en tête.
5. **Idempotence** : `(actor_admin_id, idempotency_key)` + hash payload (rejet si contenu différent — AUD-09).

---

## 4. Contrats RPC

### `admin_suspend_listing(p_listing_id, p_reason_code, p_justification, p_report_ids, p_idempotency_key)`

- Transitions : **`active` | `hidden` → `suspended`**.
- Motif obligatoire (enum serveur).
- `OTHER_POLICY_VIOLATION` : justification ≥ 10 caractères.
- Signalements liés : tableau optionnel, validé contre `reports.listing_id`.
- Retour JSON : `{ success, idempotent, event_id, listing_id, status }`.

### `admin_reactivate_listing(p_listing_id, p_justification, p_idempotency_key, p_target_status)`

- Source : **`suspended` uniquement**.
- Justification obligatoire (≥ 10 car.).
- Cible : `active` ou `hidden` ; défaut = **`status_before`** du dernier événement `suspend`, sinon **`active`** (MOD-09 historique sans journal).
- Aucune effacement de l’historique de suspension.

---

## 5. Motifs de modération

| Code serveur | Alignement `reportReasons.ts` | Note |
|--------------|-------------------------------|------|
| FRAUD | `scam` | |
| PROHIBITED_ITEM | `prohibited_product` | |
| COUNTERFEIT | _(nouveau code admin)_ | |
| INAPPROPRIATE_CONTENT | `abusive_content` | |
| SPAM_DUPLICATE | `duplicate` | |
| MISLEADING_CONTENT | `misleading_price` | |
| WRONG_CATEGORY | `wrong_category` | Pas d’auto-sanction catégorie — **décision admin** |
| IRRELEVANT_CONTENT | — | |
| PRIVACY_VIOLATION | — | |
| OTHER_POLICY_VIOLATION | `other` | Justification admin **obligatoire** |
| REACTIVATION | _(réactivation only)_ | |

Aucun texte CGU / juridique — codes **techniques** stables.

---

## 6. Journal & outbox (LOT 3)

**Événement :** `action_type`, `status_before/after`, `reason_code`, `justification`, `actor_admin_id`, `linked_report_ids`, `idempotency_*`, `action_source = admin_rpc`.

**Outbox :** `listing_suspended` | `listing_reactivated`, `recipient_user_id` = propriétaire, `payload` JSON (event_id, listing_id, reason_code, justification_admin…), `delivery_status = pending`.

---

## 7. Sécurité & permissions

| Contrôle | Résultat |
|----------|----------|
| RPC EXECUTE | `authenticated` + `authenticator` uniquement |
| Anon / vendeur / tiers | **Refus** (ADM-02…04) |
| Usurpation acteur | Pas de paramètre client — `actor_admin_id := auth.uid()` |
| Lecture audit API | **Aucune** table exposée PostgREST (HTTP-05) |
| Marketing vs T&S | **Même** `is_admin()` aujourd’hui — isolation rôle **LOT 2** (ADR-001) |
| Contournement UPDATE direct admin | **Encore possible** via RLS `listings_admin_all` (Web legacy — ADM-07 **PARTIAL**) |

---

## 8. Matrice transitions (admin RPC)

| De \\ Vers | suspended | active | hidden | sold | draft |
|----------|-----------|--------|--------|------|-------|
| active | ✓ suspend | — | — | — | — |
| hidden | ✓ suspend | — | — | — | — |
| suspended | — | ✓ reactivate* | ✓ reactivate* | — | — |
| sold / draft / suspended→sold | **refus** | | | | |

\*Reactiver restaure `status_before` ou cible explicite.

---

## 9. Résultats tests

### SQL — `mod01_lot1b_admin_tests.sql` (QA 55432)

| Groupe | IDs couverts | Résultat |
|--------|--------------|----------|
| ADM | 02–04 (01 via MOD-01) | **PASS** |
| MOD | 01, 02, 06, 07, 09 (visibilité discovery) | **PASS** |
| AUD | 01, 03, 05, 09 | **PASS** |

### HTTP — `mod01_lot1b_http_gate.py` (PostgREST **56099**)

| ID | Résultat |
|----|----------|
| HTTP-01 suspend admin | **PASS** (st 200, `suspended`) |
| HTTP-02 reactivate | **PASS** |
| HTTP-03 refuse non-admin / anon | **PASS** |
| HTTP-04 persistance | **PASS** (2 events) |
| HTTP-05 fuite audit | **PASS** (pas d’API lecture) |

### Non-régression

| ID | Résultat | Note |
|----|----------|------|
| REG-01 | **PASS** | `v5_02a_listing_lifecycle_tests.sql` (rejoué sur demande) |
| REG-02 | **PASS** | `mod01_lot1a_rpc_security_tests.sql` |
| REG-03 | **PASS** | `mod01_lot1c_reports_tests.sql` après purge reports QA |
| REG-04 / 05 | **PASS** | Scripts HTTP/SQL 1C inchangés fonctionnellement |
| REG-07 | **PASS** | Aucun fichier MCC |
| REG-08 | **PASS** | `REPORT_STATUS_WRITES_ENABLED` non touché (Web) |

---

## 10. Visibilité publique (fixtures)

- `get_v5_discovery_listing_ids` : annonce `suspended` **absente** — **PASS**.
- Pas d’audit Home Feed / recherche / images (hors périmètre sauf fuite confirmée).

---

## 11. Rollback

| Étape | Résultat |
|-------|----------|
| `mod01_lot1b_rollback.sql` | DROP RPC + outbox + **conserve** lignes audit existantes si retrait migration seul |
| Re-apply `20261205120000` | **PASS** |
| Listings déjà suspendus | **Non réactivés** automatiquement |

**Hash migration :** `7508edc85a599b8e9b102a36c6c0422688a62d36f90cda092c7dc515bac9cfa2`

---

## 12. Fichiers (working tree)

- `supabase/migrations/20261205120000_mod01_lot1b_admin_listing_moderation.sql`
- `supabase/scripts/mod01_lot1b_admin_tests.sql`
- `supabase/scripts/mod01_lot1b_http_gate.py`
- `supabase/scripts/mod01_lot1b_rollback.sql`
- `docs/trust-safety/MOD01_LOT1B_GATE.md`

---

## 13. LOT 2 / LOT 3 (préparation)

| Lot | Livrable préparé |
|-----|------------------|
| **LOT 2 (MCC)** | RPC prêtes ; remplacer `updateListingStatusAction` par appels RPC + affichage audit |
| **LOT 3** | `listing_moderation_notify_outbox` + payload contractuel ; **zéro** appel Resend |

---

## 14. Réserve HTTP-A05 (LOT 1A)

| État |
|------|
| **Inchangé** : HTTP `service_role` sur `create_system_report_for_listing` → **401** sur bridge 56099 |
| Validation métier : SQL JWT `service_role` **PASS** (script 1A existant) |
| **Pas d’assouplissement** sécurité / secrets |

---

## 15. Blockers & limites

1. **ADM-07** : chemin Web UPDATE direct admin **sans motif/audit** — migration LOT 2.
2. **ADM-06** : pas de rôle marketing distinct en base.
3. **AUD-04 / AUD-06 / AUD-07 / AUD-08** : partiellement couverts par design transactionnel + idempotence ; pas de test concurrence multi-session formalisé.
4. **REG-03** : nécessite purge reports QA si suite HTTP 1C exécutée juste avant (effets hors transaction).

---

## 16. Verdict

| Dimension | Verdict |
|-----------|---------|
| **Global** | **`MOD01_LOT1B_PASS`** |
| Sécurité administrative | **PASS** (RPC) / **PARTIAL** (legacy UPDATE) |
| Suspension / réactivation | **PASS** |
| Historique / atomicité | **PASS** |
| Idempotence | **PASS** |
| HTTP | **PASS** (1B) |
| Non-régression | **PASS** (avec note REG-03) |
| Rollback | **PASS** |
| **GO LOT 2** | **OUI** (intégration MCC + retrait UPDATE legacy) |
| **GO déploiement PROD** | **NON** |

### Score : **9 / 10**

- **(+)** RPC atomiques, audit append-only, outbox LOT 3, motifs validés, V5-02A/1A/1C préservés, HTTP admin réels, pas de MCC/Resend.
- **(−)** Legacy Web UPDATE admin ; rôle marketing non scindé ; HTTP-A05 service_role non résolu ; tests concurrence limités.

**STOP** — Aucun commit, push, déploiement, écriture PROD, LOT 2 code MCC.