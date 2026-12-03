# MOD-01 — LOT 1A — Gate sécurité serveur

**Date :** 2026-12-03  
**Branche :** `feat/mod01-trust-safety` (depuis `55d7f491`, ex `feat/marketing-command-center-v2-1-lifecycle`)  
**PROD :** `ainzxommczlyjhymuwgu` — **aucune écriture PROD** durant ce lot.  
**QA locale :** conteneur `youmbia-v5-02a-qa-20261101` (PostgreSQL 17.6, baseline V5-02A restaurée).

---

## 1. Baseline Git

| Élément | Valeur |
|---------|--------|
| HEAD initial / final | `55d7f4917f5446df6f84483eb5739073e3296451` |
| Branche créée | `feat/mod01-trust-safety` |
| Rapports LOT 0 préservés | `docs/trust-safety/MOD01_LOT0_*.md` intacts |
| Commit | **Aucun** (attente validation gate) |
| Push / EAS / déploiement | **Aucun** |

---

## 2. Diagnostic exact — `create_system_report_for_listing`

| Attribut | Valeur (PROD / baseline `baseline-reconstructed.sql`) |
|----------|--------------------------------------------------------|
| Signature | `public.create_system_report_for_listing(uuid, text, text)` — une seule surcharge observée |
| Langage | `plpgsql` |
| Sécurité | `SECURITY DEFINER` |
| Owner | `postgres` |
| `search_path` (avant) | `public` |
| Effet | `DELETE` signalements système existants (`reporter_user_id IS NULL`) puis `INSERT` dans `public.reports` |
| Statut listing | **Aucune** modification |
| Triggers listing | Aucun déclenché par la RPC |
| RLS contournée | Oui (DEFINER) pour `INSERT`/`DELETE` sur `reports` |
| Contrôle d'identité (avant) | **Aucun** — tout appelant avec `EXECUTE` pouvait forger `reporter_user_id = NULL` |
| Grants PROD (LOT 0 BIS) | `anon` **et** `authenticated` : `EXECUTE` = true |
| RLS `reports` insert direct | `reporter_user_id = auth.uid()` — usurpation système **uniquement** via cette RPC |

**Appelants applicatifs identifiés :**

| Client | Fichier | Rôle |
|--------|---------|------|
| Web | `Youmbia-web/lib/data/listings.ts` ~L1252 | Après publication `active`, `suspicious_auto` sur **l'annonce du vendeur connecté** |
| Mobile | — | **Aucun** appel RPC |
| Admin / Edge / cron | — | **Non trouvé** dans le périmètre audité |

**Bug historique (QA baseline) :** ancien corps SQL listait la colonne `status` sans valeur (`INSERT … status`) → erreur runtime ; le contournement **restait atteignable** (preuve : exécution du corps DEFINER avant échec INSERT).

---

## 3. Risque démontré (environnement isolé)

**Commande (preuve usurpation — avant durcissement) :**

```bash
docker exec -i youmbia-v5-02a-qa-20261101 psql -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN;
DO $$
BEGIN
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', gen_random_uuid()::text, 'role', 'authenticated')::text, true);
  BEGIN
    PERFORM public.create_system_report_for_listing(gen_random_uuid(), 'fake', 'x');
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'caller reached DEFINER body: %', SQLERRM;
  END;
  RESET ROLE;
END $$;
SELECT has_function_privilege('anon',
  'public.create_system_report_for_listing(uuid,text,text)', 'EXECUTE') AS anon_exec;
ROLLBACK;
SQL
```

**Résultat observé :**

- `anon_exec = t`
- `NOTICE: caller reached DEFINER body: INSERT has more target columns than expressions` (signature insert historique cassée, **pas** refus d'autorisation)

**Risque réel infirmé comme « non exploitable » :** **non** — un attaquant authentifié atteignait la logique système ; sur une variante PROD où l'INSERT réussit, il peut **polluer la file admin** avec des faux signalements « système » (sans suspension directe).

**Première itération de durcissement (rejetée en QA) :** test d'appui sur `current_user IN ('postgres', …)` → contournement en tests superuser (`SEC-03 FAIL`). Corrigé en `session_user` + rôle JWT (voir §4).

---

## 4. Correctifs réalisés

**Migration :** `supabase/migrations/20261203120000_mod01_lot1a_harden_system_report_rpc.sql`  
**SHA-256 :** `aa582bfe468ca3135ea8120aa5f21d4cd0551c4cfbe728d06406ab13eb5f0181` (version finale gate JWT `v_jwt_role`)

**Changements :**

1. **Autorisation dans la fonction**
   - `service_role` (JWT) ou `session_user` privilégié sans `auth.uid()` → motifs arbitraires (workers).
   - Sinon : `auth.uid()` obligatoire, motif **uniquement** `suspicious_auto`, **propriétaire** de `p_listing_id`.
2. **`search_path = ''`** + références qualifiées `public.*`.
3. **INSERT corrigé** : `status = 'open'::report_status` (5 colonnes / 5 valeurs).
4. **ACL :** `REVOKE` `PUBLIC` + `anon` ; `GRANT EXECUTE` `authenticated` + `service_role` uniquement.

**V5-02A :** **non modifiée** — `md5(guard_listing_lifecycle_owner)` après tests = `37adefe3c6d1ffb9e34a08887543d509` (inchangé).

---

## 5. Fichiers modifiés / ajoutés (LOT 1A)

| Fichier | Rôle |
|---------|------|
| `supabase/migrations/20261203120000_mod01_lot1a_harden_system_report_rpc.sql` | Durcissement RPC + ACL |
| `supabase/scripts/mod01_lot1a_rpc_security_tests.sql` | Gate SEC-01…07 |
| `supabase/scripts/mod01_lot1a_rpc_exploit_demo.sql` | Preuve exploit pré-durcissement |
| `docs/trust-safety/MOD01_LOT1A_GATE.md` | Ce rapport |

Aucun fichier Mobile / Web / MCC modifié.

---

## 6. Compatibilité appelants

| Appelant | Impact |
|----------|--------|
| Web publication + `suspicious_auto` (owner) | **Conservé** — validé SEC-04 |
| Mobile | **Aucun** (n'appelle pas la RPC) |
| `anon` | **Refusé** (plus de `EXECUTE` + garde corps) |
| Autre utilisateur authentifié | **Refusé** — SEC-03 |
| `service_role` | **Conservé** (EXECUTE + branche privilégiée) |

---

## 7. Résultats tests — Sécurité RPC (QA docker)

```bash
docker exec -i youmbia-v5-02a-qa-20261101 psql -U postgres -d postgres -v ON_ERROR_STOP=1 \
  < supabase/migrations/20261203120000_mod01_lot1a_harden_system_report_rpc.sql

docker exec -i youmbia-v5-02a-qa-20261101 psql -U postgres -d postgres -v ON_ERROR_STOP=1 \
  < supabase/scripts/mod01_lot1a_rpc_security_tests.sql
```

| ID | Résultat |
|----|----------|
| SEC-01 | **PASS** — anon refusé |
| SEC-02 | **PASS** (couvert avec SEC-03) |
| SEC-03 | **PASS** — pas d'usurpation tiers |
| SEC-04 | **PASS** — owner + `suspicious_auto` |
| SEC-05 | **PASS** — motif arbitraire refusé |
| SEC-06 | **PASS** — statut listing inchangé |
| SEC-07 | **PASS** — `anon` sans EXECUTE ; `authenticated` + `service_role` avec EXECUTE |

Sortie finale : `NOTICE: MOD01 LOT1A RPC security: ALL SEC PASS`.

**ACL post-durcissement (QA) :** `anon=false`, `authenticated=true`.

---

## 8. Résultats — Lifecycle V5-02A

```bash
docker exec -i youmbia-v5-02a-qa-20261101 psql -U postgres -d postgres -v ON_ERROR_STOP=1 \
  < supabase/scripts/v5_02a_listing_lifecycle_tests.sql
```

| Suite | Résultat |
|-------|----------|
| `v5_02a_listing_lifecycle_tests.sql` | **PASS** — matrices 25+25, RLS, modérateur, renouvellement, photos (aligné historique **67** assertions) |

**Correspondance tests demandés :**

| ID | Couverture |
|----|------------|
| LIF-01 | Owner `suspended→active` interdit (matrice owner) |
| LIF-02 | Cross-user (PASS cross-user RLS) |
| LIF-03 | Admin restoration / suspension (NOTICE modérateur) |
| LIF-04…07 | Publication, modifications, masquage, sold, transitions indirectes — matrices + renewal |

---

## 9. Non-régression et limites

| Limite | Détail |
|--------|--------|
| Recette PROD | Migration **non appliquée** sur `ainzxommczlyjhymuwgu` |
| QA vs PROD | Tests sur clone Docker V5-02A, pas stack Kong/PostgREST complète |
| PostgREST | Pas de test HTTP JWT bout-en-bout (SEC validés en SQL + rôles) |
| Performance | Non mesurée (fonction légère, pas de régression attendue) |
| `service_role` motif libre | Comportement voulu pour workers futurs |

---

## 10. Rollback

Sur environnement où la migration aurait été appliquée :

1. Restaurer la définition PROD antérieure de `create_system_report_for_listing` (extrait catalogue ou sauvegarde).
2. Restaurer grants : `GRANT EXECUTE TO anon, authenticated` (état actuel PROD).
3. **Ne pas** toucher `listings_guard_lifecycle_owner`.

Rollback fichier seul : transaction inverse `BEGIN;` + `CREATE OR REPLACE` version précédente + grants historiques.

---

## 11. Préparation LOT 1C (sans implémentation)

| Sujet | Constat |
|-------|---------|
| Fichiers Mobile `listing_reports` | `src/services/reports/submitReport.ts`, `reportListing.ts`, tests |
| Contrat PROD `reports` | `listing_id`, `reporter_user_id`, `reason`, `message`, `status`, `created_at` |
| Table `listing_reports` PROD | **Absente** (LOT 0 BIS) |
| App mobile store `5.0.0` (`app.json`) | Insère encore `listing_reports` → **cassé en PROD** |
| Couche compat serveur | **Non requise** pour la RPC 1A ; LOT 1C : basculer insert vers `reports` |
| RLS | `reports_authenticated_insert` avec `reporter_user_id = auth.uid()` |
| Motifs | Mobile : codes `reportReasons.ts` ; Web : texte libre + rate limit 5/h |

**Recommandation LOT 1C :** **GO** — priorité haute correction `submitReport` → `reports`.

---

## 12. Verdict final

| Verdict global | **`MOD01_LOT1A_PASS`** |
|----------------|------------------------|
| Sécurité RPC | **PASS** (local QA) |
| Lifecycle | **PASS** |
| Non-régression | **PASS** |
| Compatibilité anciennes versions | **PASS** (Web légitime inchangé ; Mobile n'utilise pas la RPC) |
| LOT 1C recommandé | **GO** |
| Déploiement PROD | **NO GO** (migration non déployée) |

### Auto-évaluation : **9 / 10**

- **(+)** Risque démontré isolé, correctif minimal, SEC-01…07 PASS, V5-02A rejouée, pas de toucher V5-02A, appelant Web préservé, bug INSERT status corrigé.
- **(−)** Pas de validation PostgREST/PROD live ; premier patch `current_user` détecté et corrigé avant gate ; conteneur QA ≠ prod complète.

**STOP** — Aucun lot suivant sans validation explicite et **GO déploiement** séparé pour la migration `20261203120000`.

---

## 13. FINAL GATE (2026-12-03)

### Préflight

| Contrôle | Résultat |
|----------|----------|
| Branche | `feat/mod01-trust-safety` |
| HEAD commit LOT 1A | `a95db18a21622110c53c31a1c4125a20b8fb0435` (parent `55d7f491`) |
| Roadmap / ADR-001 | `docs/trust-safety/MOD01_ROADMAP.md` (hors commit 1A) |
| `20261101080731_v5_02a` | **0 ligne** de diff |
| Hors périmètre staged | `eas.json`, `package.json`, `package-lock.json` **exclus** du commit |

### A — `suspicious_auto` (supplémentaire)

Script : `supabase/scripts/mod01_lot1a_final_supplementary_tests.sql` — **ALL PASS**

| ID | Résultat |
|----|----------|
| AUTO-01 | Tiers : owner ne peut pas cibler l'annonce `other_id` |
| AUTO-02 | Motif arbitraire refusé (`suspicious_auto_server`) |
| AUTO-03 | Aucune suspension indirecte (statut listing inchangé) |
| AUTO-04 | Dédup : 5 appels → **1** ligne `reporter_user_id IS NULL` par `listing_id` |
| Saturation file | **Limite connue** : pas de rate-limit RPC global ; Web `createReportAction` = 5/h/user sur insert direct `reports` ; boucle RPC owner limitée par dédup par annonce |

### B — Contextes JWT / grants

| CTX | Résultat |
|-----|----------|
| CTX-01 | `authenticated` sans `sub` → refus |
| CTX-02 | `anon` → `insufficient_privilege` |
| CTX-03 | `service_role` JWT → autorisé |
| CTX-04 | Admin sans ownership → refus (pas d'élévation via `is_admin` dans RPC) |
| CTX-05 | `PUBLIC` / `anon` sans `EXECUTE` effectif |
| HTTP PostgREST | **NOT RUN** — stack `youmbia-v5-sql-qa` sans RPC sur DB ; QA = PostgreSQL rôles + JWT simulé |

### C — Migration / rollback

| Contrôle | Résultat |
|----------|----------|
| Transactionnelle | `BEGIN/COMMIT` dans migration |
| Rollback drill | `mod01_lot1a_rollback_prod_baseline.sql` → `anon` EXECUTE `t` → re-apply → `f` → **SEC PASS** |
| Risque rollback | Réouverture usurpation + grants `anon` |
| V5-02A post-fix JWT | **PASS** (suite complète) |

### Tests HTTP

**Non exécutés** (environnement local sans PostgREST aligné sur baseline V5-02A). Staging : voir ci-dessous.

### Préparation staging (sans apply)

| Élément | Détail |
|---------|--------|
| PROD | `ainzxommczlyjhymuwgu` |
| Staging documenté | `wagvrytcguutgbjzhvak` (YOUMBIA-PUSH-QA) — statut CLI **INACTIVE** ; **ne pas confondre avec PROD** |
| Séquence | 1) Snapshot schéma 2) `20261203120000_mod01…` 3) SEC + supplementary + V5-02A 4) smoke Web publish + RPC 5) rollback script en reserve |
| GO staging | JWT role fix déployé + HTTP 401/403 anon + owner OK |
| NO GO | anon EXECUTE encore true / SEC échec |

### Commit local (périmètre MOD-01 uniquement)

Voir §14 ci-dessous après `git commit`.

### Verdict FINAL GATE

| Verdict | **`MOD01_LOT1A_FINAL_PASS`** |
|---------|------------------------------|
| Score | **9,5 / 10** — tous contrôles SQL PASS ; HTTP staging/PROD reste à faire avant deploy |
| Déploiement PROD | **NO GO** |
| Push | **NO GO** |

## 14. Enregistrement commit

| Champ | Valeur |
|-------|--------|
| SHA | `a95db18a21622110c53c31a1c4125a20b8fb0435` |
| Branche | `feat/mod01-trust-safety` |
| Parent | `55d7f4917f5446df6f84483eb5739073e3296451` |
| Message | `fix(security): harden listing system report RPC (MOD01 LOT 1A)` |

**Fichiers commités (8) :**

- `docs/trust-safety/MOD01_LOT0_AUDIT.md`
- `docs/trust-safety/MOD01_LOT0_BIS_GATE.md`
- `docs/trust-safety/MOD01_LOT1A_GATE.md`
- `supabase/migrations/20261203120000_mod01_lot1a_harden_system_report_rpc.sql`
- `supabase/scripts/mod01_lot1a_rpc_security_tests.sql`
- `supabase/scripts/mod01_lot1a_rpc_exploit_demo.sql`
- `supabase/scripts/mod01_lot1a_final_supplementary_tests.sql`
- `supabase/scripts/mod01_lot1a_rollback_prod_baseline.sql`

**Non commités (hors périmètre) :** `eas.json`, `package.json`, `package-lock.json`, travaux MCC, etc.

**État Git post-commit :** commit local uniquement — **aucun push**.