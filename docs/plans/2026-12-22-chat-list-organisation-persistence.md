# Chat-list organisation persistence Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Persist the sidebar "Organise chats" choices (sort, grouping, show-details) per connection so they survive app restarts, closing issue #622.

**Architecture:** The choices live in `NgSessionsModel` (`lib/nextgen/ui/sessions_sidebar.dart`) as in-memory fields. Persist them as one JSON string in SharedPreferences under a per-connection key, following the exact precedent of the Groups fold toggle (`nextgen.sidebar.groups_collapsed.<connectionId>`): load in the model constructor and on connection switch, save fire-and-forget in the setters. Add the new key prefix to the config-backup allowlist so backups carry it.

**Tech Stack:** Flutter/Dart, SharedPreferences, flutter_test.

**Spec:** GitHub issue #622 (rusty4444/ares) — "make the chat-list grouping and sort choice stick between app launches".

## Global Constraints

- Per-connection key, matching the fold precedent (`scope.connection.id`, not connection+profile).
- Enum values stored by `name` string; unknown or corrupt stored values fall back to the defaults (`recent` / `standard` / `false`) without crashing and without overwriting the stored value.
- A stored `project` group on a gateway that does not support project grouping must degrade to `standard` for display while leaving the stored value untouched, so it returns when the user switches back to a capable gateway. The existing direct-field fallbacks (`_group = SessionGroup.standard` at the scope-switch guard and the unsupported-exception paths) already bypass persistence — keep them direct assignments.
- Prefs writes are `unawaited(... .catchError(...))`, same idiom as `_toggleGroupsCollapsed`.
- No new l10n strings; no gateway/protocol change.
- Gate on `flutter analyze --no-pub --fatal-infos`, never `dart format --set-exit-if-changed` (repo is not format-clean).

## Review Focus

- Corrupt prefs value (not JSON, wrong types, unknown enum names) → defaults, no crash, stored value preserved for the next launch.
- Stored `project` on an unsupported gateway → display falls back to `standard`, prefs string still says `project`.
- Shadow survival guarantee: while a `project` choice is only shadowed for display (whether the gateway was already known unsupported at load, proved unsupported mid-session, or revoked support at runtime), an unrelated sort or details change must persist the shadowed `project`, not the displayed `standard`. An explicit group choice is the only thing that overwrites it.
- Connection switch isolation → the new connection's stored choices load; the previous connection's value is not written under the new key.
- Load must not write back (a load that persists would re-materialise defaults and erase a value the fallback only shadowed).
- Backup round-trip carries the new prefix (prefix allowlist, not the exact-key allowlist).

---

### Task 1: Persist organisation in `NgSessionsModel`

**Files:**
- Modify: `lib/nextgen/nextgen_preferences.dart` (add key prefix constant next to `sidebarGroupsCollapsedKeyPrefix`, ~line 256)
- Modify: `lib/nextgen/ui/sessions_sidebar.dart` (`NgSessionsModel`: fields at ~492-504, constructor at ~82, scope setter reset block at ~160-174)
- Test: `test/nextgen_sidebar_organisation_persistence_test.dart` (new)

**Interfaces:**
- Consumes: `NgScope.prefs` (SharedPreferences), `SessionSort`/`SessionGroup` enums from `lib/core/widgets/session_organisation.dart`.
- Produces: `NextGenPreferences.sidebarOrganisationKeyPrefix = 'nextgen.sidebar.organisation.'`; stored value is a JSON object string `{"sort": "<SessionSort.name>", "group": "<SessionGroup.name>", "details": <bool>}` at key `sidebarOrganisationKeyPrefix + connection.id`. `NgSessionsModel.sort`, `.group`, `.details` keep their public getter/setter shape (setters now persist).

- [ ] **Step 1: Write the failing tests** in `test/nextgen_sidebar_organisation_persistence_test.dart`. Build a lean model harness by copying the fake-gateway/fake-api/`NgScope` construction from `test/nextgen_sidebar_project_grouping_test.dart` (lines 59-226), trimmed to what a model-only test needs (no widget pump). Use the literal key string `'nextgen.sidebar.organisation.c-622'` in tests (not the constant) so the RED run is behavioral, not a compile error. Tests:
  1. `restores saved sort, group and details from prefs` — seed `{"sort":"cost","group":"project","details":true}` (gateway supports projects), construct model, expect `model.sort == SessionSort.cost`, `model.group == SessionGroup.project`, `model.details == true`.
  2. `writes organisation to prefs when a choice changes` — fresh prefs, `model.group = SessionGroup.status`, `model.sort = SessionSort.tokens`, `model.details = true`, then `await prefs.reload()` and expect the JSON string at the key to decode to `{"sort":"tokens","group":"status","details":true}`.
  3. `corrupt stored value falls back to defaults without crashing` — seed `'not json'`, expect defaults; then seed `'{"group":"quicksort"}'`, expect `SessionGroup.standard` (unknown name) and defaults elsewhere.
  4. `choices are per connection` — seed the key for `c-622`, construct the model on a connection with id `c-other`, expect defaults.
  5. `stored project group on an unsupported gateway shows standard but keeps the stored value` — use the `preProbeUnsupported` pattern from the sibling test so `projectsGroupingSupported` is false, seed `{"group":"project"}`, expect `model.group == SessionGroup.standard` and the prefs string still contains `"project"`.

- [ ] **Step 2: Run tests to verify they fail for the right reason**

Run: `env -u PYTHONPATH flutter test test/nextgen_sidebar_organisation_persistence_test.dart` (with `export PATH=/home/jon/flutter/bin:$PATH`)
Expected: FAIL on assertions (model returns defaults / prefs never written), not compile errors.

- [ ] **Step 3: Implement**
  - `nextgen_preferences.dart`: `static const sidebarOrganisationKeyPrefix = 'nextgen.sidebar.organisation.';`
  - `sessions_sidebar.dart` in `NgSessionsModel`:
    - `String get _organisationKey => NextGenPreferences.sidebarOrganisationKeyPrefix + _scope.connection.id;`
    - Convert `sort` and `details` to backing fields with setters that: return if unchanged, assign, `notifyListeners()`, then `unawaited(_scope.prefs.setString(_organisationKey, _encodeOrganisation()).catchError((Object _) => ''))`. Add the same persist call to the existing `group` setter (after `notifyListeners()`, keeping the projects-overview kick).
    - `_encodeOrganisation()` returns `jsonEncode({'sort': sort.name, 'group': _group.name, 'details': details})`.
    - `_loadOrganisation()` reads `prefs.getString`, `jsonDecode` inside try/catch, parses each field with `SessionSort.values.firstWhere((v) => v.name == ..., orElse: () => SessionSort.recent)` (same shape for group/details), assigns the backing fields directly (no persist, no notify — callers notify or are mid-construction).
    - Call `_loadOrganisation()` in the constructor (before `_listen()`) and in the scope setter's full-switch branch immediately before the existing `projectsGroupingSupported` fallback check at ~line 170, so the fallback can shadow a stored `project`.

- [ ] **Step 4: Run tests to verify they pass**, then `flutter analyze --no-pub --fatal-infos` is clean for touched files.

- [ ] **Step 5: Commit**

```bash
git add lib/nextgen/nextgen_preferences.dart lib/nextgen/ui/sessions_sidebar.dart test/nextgen_sidebar_organisation_persistence_test.dart
git commit -m "feat: persist chat-list sort, grouping and details per connection (#622)"
```

### Task 2: Carry the preference through config backup

**Files:**
- Modify: `lib/core/services/config_backup_service.dart` (`preferenceKeyPrefixes`, ~line 190)
- Test: `test/config_backup_service_test.dart` (extend the existing per-connection prefix round-trip rows at ~lines 165/258)

**Interfaces:**
- Consumes: `NextGenPreferences.sidebarOrganisationKeyPrefix` from Task 1.
- Produces: backup export/import includes `nextgen.sidebar.organisation.*` keys.

- [ ] **Step 1: Write the failing test** — add `'nextgen.sidebar.organisation.c-1': '{"sort":"cost","group":"project","details":true}'` to the source prefs of the existing prefix round-trip test and assert the target prefs returns the identical string after import.

- [ ] **Step 2: Run to verify it fails** (`config_backup_service_test.dart` only; expect the new assertion failing with null).

- [ ] **Step 3: Add `NextGenPreferences.sidebarOrganisationKeyPrefix` to `preferenceKeyPrefixes`.**

- [ ] **Step 4: Run the file to verify it passes.**

- [ ] **Step 5: Commit**

```bash
git add lib/core/services/config_backup_service.dart test/config_backup_service_test.dart
git commit -m "feat: include chat-list organisation in config backups (#622)"
```

### Task 3: Neighbor verification

- [ ] Run `flutter test test/nextgen_sidebar_project_grouping_test.dart test/nextgen_sidebar_agents_test.dart test/config_backup_service_test.dart` — zero new failures vs a pristine `origin/main` worktree if any fail (attribute before fixing).
- [ ] Mutation battery: revert load → test 1 red; revert save → test 2 red; revert corrupt-guard orElse → test 3 red; revert per-connection keying → test 4 red; each restore verified byte-clean (`git status --porcelain` empty).
