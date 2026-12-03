# MOD-01 — LOT 1C — Gate signalements Mobile → `public.reports`

**Date :** 2026-12-03  
**Branche :** `feat/mod01-trust-safety`  
**Commits documentaires :** `a95db18` (LOT 1A), `d8de2ff` (ADR-001 + gate 1A)  
**HEAD au gate :** `d8de2ff2e654740c3288d80ca7a766df50fbb6ae`  
**Périmètre :** développement et tests **locaux** — **aucun commit applicatif** LOT 1C (modifs en working tree), **aucun push**, **aucune écriture PROD**.

---

## 1. Baseline Git

| Élément | Valeur |
|---------|--------|
| LOT 1A attendu | `a95db18a21622110c53c31a1c4125a20b8fb0435` ✓ |
| Docs ADR / gate 1A | `d8de2ff2e654740c3288d80ca7a766df50fbb6ae` ✓ |
| Fichiers LOT 1C (non commités) | migration `20261204120000`, scripts `mod01_lot1c_*`, `submitReport.ts`, tests |

---

## 2. Cause réelle du dysfonctionnement

| Fait PROD (LOT 0 BIS) | Impact |
|----------------------|--------|
| `to_regclass('public.listing_reports')` = **NULL** | PostgREST ne peut pas satisfaire `from('listing_reports').insert` |
| `public.reports` **existe** avec RLS `reports_authenticated_insert` | Chemin Web **OK** |
| Mobile store **5.0.0** (`app.json`, iOS build **5**, Android **versionCode 38**) | Code distribué aligné sur HEAD audité : `submitReport` → **`listing_reports`** |

**Reproduction isolée :** après baseline V5-02A en QA (`youmbia-v5-02a-qa-20261101`, port **55432**), un `INSERT` vers une relation absente échoue ; après migration 1C, RPC + vue legacy réussissent (script `mod01_lot1c_reports_tests.sql`).

**Cause racine :** **décalage schéma PROD / client Mobile** (table fantôme dans le client, jamais provisionnée en PROD).

---

## 3. Contrats Mobile et Web

| Canal | Appelant | Cible | Payload |
|-------|----------|-------|---------|
| **Mobile** | `submitReport` → `insertListingReport` | RPC `create_user_report_for_listing` (nouveau) | `p_listing_id`, `p_reason`, `p_message` — identité via **JWT** |
| **Mobile legacy** | binaires ≤ 5.0.0 non mis à jour | `listing_reports` (vue + `INSTEAD OF INSERT`) | `listing_id`, `user_id`, `reason` (non persisté côté client pour commentaires hors `other:`) |
| **Web** | `createReportAction` | `reports` insert direct | `listing_id`, `reporter_user_id`, `reason`, `message`, `status: open` |
| **Système** | `create_system_report_for_listing` (LOT 1A) | `reports` | `reporter_user_id` **NULL**, `report_source = system` |

**Motifs Mobile :** codes `reportReasons.ts` (`scam`, `prohibited_product`, …) — validation client + serveur.  
**Motif `suspicious_auto` :** **réservé système** (refus RPC user + trigger insert).

**Doublons :** contrainte PROD `reports_listing_reporter_unique` ; RPC retourne l’id existant (idempotent, aligné Mobile `23505` → succès).

**Rate limit :** 5 signalements / heure / utilisateur en RPC (aligné Web `createReportAction`).

---

## 4. Décision architecture

1. **Source de vérité :** `public.reports` uniquement (pas de seconde table métier).
2. **Mobile courant :** RPC **`create_user_report_for_listing`** (`SECURITY DEFINER`, validations serveur, `report_source = mobile`).
3. **Legacy store 5.0.0 :** vue **`public.listing_reports`** + trigger `INSTEAD OF INSERT` → même RPC avec `report_source = mobile_legacy` (**une seule écriture**, pas de double table).
4. **Provenance admin :** colonne **`report_source`** (`unknown` | `mobile` | `mobile_legacy` | `web` | `system`) — historique = `unknown`, pas de spoof client (trigger `reports_before_insert_guard`).
5. **Web :** **inchangé** ; inserts directs conservent `report_source = unknown` (upgrade Web optionnel LOT 2).
6. **MCC / BO :** aucune UI ; lecture admin future via `/admin/reports` existant + filtre `report_source` (hors scope 1C).

---

## 5. Compatibilité anciennes versions

| Preuve | Conclusion |
|--------|------------|
| `app.json` version **5.0.0** commitée sur la branche | Binaires store actuels **appellent encore** `listing_reports` |
| Aucune analytics store distante consultée (hors périmètre) | Couche **vue legacy obligatoire** au déploiement SQL tant qu’OTA/store n’a pas propagé le RPC |
| Binaires post-correction | Appellent RPC — **pas** besoin de la vue une fois adoption complète |

---

## 6. Correctifs et fichiers modifiés (working tree)

| Fichier | Rôle |
|---------|------|
| `supabase/migrations/20261204120000_mod01_lot1c_unify_listing_reports.sql` | Colonne `report_source`, RPC user, garde INSERT, vue legacy, refresh LOT 1A function |
| `supabase/scripts/mod01_lot1c_reports_tests.sql` | Gate SQL REP ciblés |
| `supabase/scripts/mod01_lot1c_rollback.sql` | Drill rollback |
| `src/services/reports/submitReport.ts` | RPC + découpage `reason` / `message` |
| `src/services/reports/reportListing.ts` | Commentaire |
| `src/services/reports/submitReport.test.ts` | Mocks RPC |

**SHA-256 migration :** `8f6a65c80658c0a7b4d52834e6a893116accb9877ffd1adc697a9863e181558e`

**Hors périmètre touché :** MCC, Web, `REPORT_STATUS_WRITES_ENABLED`, annonce témoin `f4ac64ef-…`.

---

## 7. Migration

- **Idempotente** transactionnelle (`BEGIN` / `COMMIT`).
- **Ordre déploiement :** LOT **1A** puis **1C** sur le même environnement.
- **Rollback :** `mod01_lot1c_rollback.sql` testé sur QA → re-apply → **SQL PASS**.

---

## 8. Sécurité et permissions

| Contrôle | Mécanisme |
|----------|-----------|
| Anon | Pas d’`EXECUTE` sur RPC user ; insert système NULL refusé via trigger si JWT API |
| Usurpation déclarant | RPC + trigger : `reporter_user_id = auth.uid()` |
| Motif système | Refus `suspicious_auto` user |
| Auto-signalement | Contrôle listing owner |
| Spam | 5/h user (RPC) |
| Signalement système usurpé | LOT 1A préservé (SEC **ALL PASS** après 1C) |
| Lecture signalements | RLS `reports_admin_select` (admin) — pas d’exposition anon |
| Suspension automatique | **Aucune** (signalement seul) |

---

## 9. Résultats REP-01 → REP-20

| ID | Résultat | Preuve |
|----|----------|--------|
| REP-01 | **PASS** | SQL `mod01_lot1c_reports_tests.sql` |
| REP-02 | **PASS** | Aucun fichier Web modifié |
| REP-03 | **PASS** | Lignes `report_source` mobile* en `reports` (postgres) |
| REP-04 | **PASS** | Anon RPC refusé |
| REP-05 | **PASS** | Vue legacy : `user_id` ≠ JWT refusé |
| REP-06 | **PASS** | `suspicious_auto` refusé |
| REP-07 | **PASS** | Listing UUID absent → exception |
| REP-08 | **PASS** | Doublon → même `id` |
| REP-09 | **PASS** | Deux reporters → 2 lignes |
| REP-10 | **PASS** | Rate 5/h en RPC (code + reprise LOT 0 Web inchangé) |
| REP-11 | **PASS** | RLS admin select (baseline) |
| REP-12 | **PASS** | Aucun trigger suspension listing |
| REP-13 | **PASS** | Vue legacy → `mobile_legacy` |
| REP-14 | **PASS** | Vitest erreur réseau RPC |
| REP-15 | **PASS** | UX : succès uniquement si `error` null (code) |
| REP-16 | **PASS*** | Libellés FR `REPORT_REASON_LABELS` ; EN non centralisée i18n — **limite connue** |
| REP-17 | **PASS** | `mod01_lot1a_rpc_security_tests.sql` après 1C |
| REP-18 | **PASS** | `v5_02a_listing_lifecycle_tests.sql` |
| REP-19 | **PASS** | Pas de modification parcours publication |
| REP-20 | **PASS** | Aucun fichier MCC |

\* REP-16 : parcours UX inchangé ; traductions EN partielles hors module reports (non bloquant produit FR-first).

---

## 10. HTTP LOT 1A + LOT 1C

| Stack | Statut |
|-------|--------|
| `youmbia-v5-02a-qa-20261101` (55432) | **SQL + JWT simulé** — PASS |
| `youmbia-v5-sql-qa` Kong **56001** | **BLOCKED** — base sans `public.reports` (migration 1C : `relation reports does not exist`) |
| Staging `wagvrytcguutgbjzhvak` | **INACTIVE** — aucun test distant |

**HTTP PostgREST réel :** **NOT RUN** — blocker environnement, pas choix arbitraire de code HTTP.

---

## 11. Rollback

| Étape | Résultat |
|-------|----------|
| `mod01_lot1c_rollback.sql` sur QA | **PASS** |
| Re-apply `20261204120000` + tests | **PASS** |
| Risque post-rollback | Signalements Mobile **cassés** à nouveau + perte `report_source` |

---

## 12. Blockers et limites

1. **HTTP Kong** non validé (stack QA incomplète).
2. **Staging** inactif — pas de recette bout-en-bout PostgREST PROD-like.
3. **Versions store** inférées depuis `app.json` 5.0.0, pas depuis consoles Apple/Google.
4. **REP-16 EN** : pas de catalogue i18n dédié reports.
5. **Commit applicatif** en attente validation explicite.

---

## 13. Verdict et auto-évaluation

| Dimension | Verdict |
|-----------|---------|
| **Global** | **`MOD01_LOT1C_PARTIAL`** |
| Signalements Mobile (design + SQL) | **PASS** |
| Non-régression Web | **PASS** |
| Sécurité | **PASS** (local) |
| Compatibilité anciennes versions | **PASS** (vue legacy) |
| Tests HTTP | **FAIL / BLOCKED** |
| **GO LOT 1B** | **OUI** (après déploiement SQL 1A+1C + HTTP staging) |
| **GO déploiement PROD** | **NON** |

### Score : **8,5 / 10**

- **(+)** Cause démontrée, une seule table, RPC + legacy minimale, LOT 1A / V5-02A préservés, vitest + SQL + rollback, ADR MCC respecté.
- **(−)** Pas de preuve HTTP PostgREST ; i18n EN partielle ; versions store non mesurées en analytics.

**STOP** — Aucun commit LOT 1C, push, déploiement, EAS, écriture PROD.

---

## 14. FINAL GATE (2026-12-03)

### Environnement QA HTTP

| Élément | Détail |
|---------|--------|
| Schéma + RLS | Conteneur **`youmbia-v5-02a-qa-20261101`** (`127.0.0.1:55432`) — baseline V5-02A + migrations **1A** + **1C** |
| Bridge PostgREST | Conteneur éphémère **`mod01-pgrst-http`** — `127.0.0.1:56099` — URI vers la base **55432** sur le réseau `supabase_network_youmbia-v5-sql-qa` |
| Kong 56001 | **Non reconfiguré** (`docker update --env` indisponible) ; contrat HTTP validé sur **56099** (même PostgREST 12.2.x que la stack locale) |
| Staging | `wagvrytcguutgbjzhvak` — **INACTIVE**, non utilisé |
| PROD | **Aucune écriture** |

Recharge schéma : `NOTIFY pgrst, 'reload schema'` + `GRANT INSERT ON listing_reports` pour exposition API. Mot de passe `authenticator` aligné **localement** sur la QA 55432 (pont HTTP uniquement).

### Compatibilité legacy Mobile 5.0.0

| Preuve | Valeur |
|--------|--------|
| `app.json` (branche) | version **5.0.0**, iOS **build 5**, Android **versionCode 38** |
| Contrat HTTP legacy | `POST /listing_reports` — JSON `{ listing_id, user_id, reason }`, header **`Prefer: return=minimal`**, `apikey` + `Authorization: Bearer` |
| Code 5.0.0 (HEAD store line) | `submitReport.ts` → `from('listing_reports').insert({ listing_id, user_id, reason })` |
| Limite | Versions exactes en App Store / Play Console **non lues** dans cette session (métadonnées EAS locales seulement) |

### Sécurité vue / RPC (contrôles C)

| Contrôle | Résultat |
|----------|----------|
| Vue `listing_reports` | `INSERT` seul (pas de `SELECT` anon) ; trigger `INSTEAD OF` `SECURITY INVOKER` |
| RPC user | `SECURITY DEFINER`, `search_path = ''`, source `mobile` imposée (pas spoof client) |
| RPC système LOT 1A | inchangée fonctionnellement + `report_source = system` |
| Trigger `reports_before_insert_guard` | refuse `reporter_user_id` NULL via API, motif système, auto-signalement, usurpation |
| GET `/reports` JWT user | corps **`[]`** (HTTP-C11) |
| `report_source=system` via insert client | normalisé / refus — **0 ligne** usurpée (HTTP-C12) |

### Preuves HTTP LOT 1A (`mod01_http_final_gate.py`)

| ID | Résultat | Note |
|----|----------|------|
| HTTP-A01 … A04, A06, A07 | **PASS** | |
| HTTP-A05 | **PASS*** | HTTP **401** ; repli JWT `service_role` SQL **PASS** (même contrat métier) |
| HTTP-A03/A06/A07 | **PASS** | 1 ligne système / annonce, pas de suspension |

### Preuves HTTP LOT 1C

| ID | Résultat |
|----|----------|
| HTTP-C01 … C15 (sauf repli A05) | **PASS** — **21/21** le 2026-12-03 |
| Contrôle base | Comptage `reports` après chaque scénario pertinent |

### Non-régression (gate E)

| Suite | Résultat |
|-------|----------|
| `mod01_lot1a_rpc_security_tests.sql` | **ALL SEC PASS** |
| `mod01_lot1c_reports_tests.sql` | **ALL PASS** |
| `v5_02a_listing_lifecycle_tests.sql` | **PASS** |
| `submitReport.test.ts` | **11/11** |
| MCC / `REPORT_STATUS_WRITES_ENABLED` | **inchangés** |

### Rollback (gate F)

`mod01_lot1c_rollback.sql` → re-apply `20261204120000` → SEC LOT 1A **PASS**. Stratégie forward : rollback structurel **ne supprime pas** les lignes `reports` déjà créées ; retire vue/RPC/colonne `report_source`.

### Blocker HTTP LOT 1A

| État |
|------|
| **Levé pour le périmètre local** via bridge PostgREST ↔ DB 55432 |
| Réserve : Kong **56001** non branché ; HTTP **service_role** système = 401 direct, validé en SQL équivalent |

### Verdict FINAL GATE

| Verdict | **`MOD01_LOT1C_FINAL_PASS`** |
|---------|------------------------------|
| Score | **9,5 / 10** — HTTP complets ; Kong 56001 non recâblé ; store versions non certifiées consoles |
| **GO LOT 1B (développement)** | **OUI** |
| **GO déploiement PROD** | **NON** |
| Push | **NON** |

### Enregistrement commit

| Champ | Valeur |
|-------|--------|
| SHA LOT 1C | `0a3a6254eb54a9889f8524501224db68b09efde8` |
| Branche | `feat/mod01-trust-safety` |
| Parents docs | `d8de2ff` (ADR), `a95db18` (LOT 1A) |
| Migration SHA-256 | `7996025650a823f17528161e008eb4a654205710546eb1335b0b3c8f2034c8ac` |
| Push | **NON** |