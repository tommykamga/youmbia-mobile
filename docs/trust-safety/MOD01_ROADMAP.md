# MOD-01 — Roadmap Trust & Safety (annonces)

**Programme :** YOUMBIA Trust & Safety — modération annonces  
**Dépôt pilote (SQL + docs) :** `youmbia-mobile`  
**Back-office et MCC :** `Youmbia-web`  
**Références :** `MOD01_LOT0_AUDIT.md`, `MOD01_LOT0_BIS_GATE.md`, `MOD01_LOT1A_GATE.md`

---

## 1. Vue d’ensemble des lots

| Lot | Statut (2026-12-03) | Objectif |
|-----|---------------------|----------|
| **0** | Terminé | Audit READ-ONLY — `MOD01_LOT0_PARTIAL` |
| **0 BIS** | Terminé | Catalogue PROD live — `MOD01_LOT0_BIS_PASS` |
| **1A** | Terminé (local) | Durcissement RPC `create_system_report_for_listing` — `MOD01_LOT1A_FINAL_PASS` |
| **1B** | Non démarré | Actions administratives / motifs (selon spec produit) |
| **1C** | Non démarré | Unification signalements Mobile → `public.reports` |
| **2** | Non démarré | Ops signalements + **audit intégration MCC** (voir ADR-001) |
| **3** | Non démarré | Notifications suspension / recours (Resend, outbox) |
| **4** | Non démarré | Règles, CGU, taxonomie sanctions |
| **5** | Non démarré | Automatisation shadow / scoring léger |
| **6** | Non démarré | Juridique, recours, clôture programme |

**Contrainte transverse (LOTS 1A–1C) :** aucune modification du Marketing Command Center (MCC) hors nécessité technique justifiée et validée explicitement.

**Déploiement PROD migration 1A :** **NO GO** tant que staging HTTP + validation explicite.

---

## 2. ADR-001 — Intégration Trust & Safety au MCC

| Champ | Valeur |
|-------|--------|
| **ID** | ADR-001 |
| **Date** | 2026-12-03 |
| **Statut** | **Accepté** |
| **Contexte** | Le back-office dispose déjà de `/admin/reports` et du YOUMBIA Marketing Command Center (`Youmbia-web/app/(admin)/admin/marketing/`). Un second centre de pilotage T&S fragmenterait l’expérience admin, la gouvernance des permissions et la maintenance. |
| **Décision** | Le module Trust & Safety **sera intégré au YOUMBIA Marketing Command Center existant**. Le MCC **ne devient pas** une application indépendante ; il **n’y aura pas** de second repository dédié T&S. |

### Principes obligatoires

1. **UI / UX :** réutiliser le layout, la navigation et le design system du MCC.
2. **Composants :** réutiliser les composants administratifs existants (listes, filtres, tables, patterns de gouvernance).
3. **Signalements :** capitaliser sur **`/admin/reports`** sans duplication fonctionnelle de file modération.
4. **Plateforme :** mutualiser services MCC, Resend, notifications et supervision **lorsque pertinent** — avec **isolation stricte** des permissions Marketing vs Trust & Safety.
5. **Compatibilité :** préserver les routes existantes et leur comportement contractuel.
6. **Auth :** une seule authentification admin — **pas** de seconde couche d’auth T&S.
7. **Dépendances :** ne pas introduire de dépendances inutiles.
8. **Périmètre LOTS 1A / 1B / 1C :** **ne pas modifier le MCC** sauf nécessité technique justifiée et hors scope T&S serveur (ex. LOT 1C = Mobile, LOT 1A = SQL).

### Conséquences

| Sujet | Implication |
|-------|-------------|
| **LOT 2** | Commencer par un **audit ciblé** de l’intégration au MCC : cartographie nav, permissions, feature flags, chevauchements avec marketing. Proposer une **évolution non destructive** de l’architecture (extensions MCC, pas fork). |
| **E10 (LOT 0)** | « Séparer nav T&S » → réinterprété : **séparation des permissions et surfaces**, pas une app ou un BO parallèle. |
| **Renommage** | Le renommage « MCC → YCC » (YOUMBIA Command Center) **n’est pas autorisé** à ce stade. |
| **Vision long terme** | Évolution **éventuelle** du MCC vers un **YOUMBIA Command Center (YCC)** regroupant Marketing, Growth, Analytics, Trust & Safety et Opérations — **documentée uniquement**, sans implémentation ni rename immédiat. |

### Non-objectifs (ADR-001)

- Créer une application T&S standalone.
- Créer un deuxième centre de pilotage ops.
- Nouveau repository ou stack auth dédiée T&S.
- Refonte ou rename MCC dans les LOTS 1A–1C.

---

## 3. Jalons par lot (rappel)

### LOT 1 — Sécurité données (découpage 1A / 1B / 1C)

| Sous-lot | Focus | Gate |
|----------|-------|------|
| 1A | RPC système, grants, compat Web `suspicious_auto` | `MOD01_LOT1A_GATE.md` |
| 1B | Actions admin / motifs structurés | À ouvrir |
| 1C | Mobile `listing_reports` → `reports` | GO recommandé (PROD sans `listing_reports`) |

### LOT 2 — Ops signalements (prérequis ADR-001)

1. Audit d’intégration MCC + `/admin/reports` (READ-ONLY, Web).
2. Plan d’extension nav / RBAC T&S dans le shell MCC existant.
3. Inbox unifiée, réactivation writes (`REPORT_STATUS_WRITES_ENABLED`), ledger — **sans** dupliquer `/admin/reports`.
4. Critères GO : permissions marketing ≠ T&S, routes legacy inchangées pour les flows existants.

### LOTS 3–6

Alignés sur `MOD01_LOT0_AUDIT.md` §12–13 (notifications, taxonomie, shadow, juridique).

---

## 4. Décisions ouvertes (hors ADR-001)

| ID | Sujet | Bloque |
|----|-------|--------|
| D-01 | Fusion `listing_reports` vs vue fédérée | LOT 1C |
| D-02 | Réactivation writes signalements | LOT 2 |
| D-03 | Conversations sur annonces suspendues | LOT 4 |
| D-04 | Apply migration `20261203120000` en staging puis PROD | Déploiement 1A |

---

## 5. Index des livrables documentaires

| Document | Rôle |
|----------|------|
| `MOD01_ROADMAP.md` | Programme, ADR, lots |
| `MOD01_LOT0_AUDIT.md` | Baseline audit |
| `MOD01_LOT0_BIS_GATE.md` | Catalogue PROD live |
| `MOD01_LOT1A_GATE.md` | Gate sécurité RPC + FINAL GATE |

---

**Dernière mise à jour :** 2026-12-03 (ADR-001). Aucun développement MCC engagé sur cette décision.