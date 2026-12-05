# Subscription Management and Declarative RSS Rules Implementation Plan

> **For agentic workers:** Use test-first implementation in the desktop session or the opted-in workflow. Steps use checkbox syntax. Do not commit or push.

**Goal:** Port local subscription definition management and the bounded, declarative part of Legado RSS fetching.

**Architecture:** Extend the app’s existing subscription repository and sheet independently of RSS. Import RSS rules as inert data and run them only at the reader’s explicit actions through the existing transport and interpreter. Keep RSS navigation state scoped to the selected feed and category.

**Tech Stack:** Dart, Flutter, Sembast, `http`, `html`, existing CSS/legacy/XPath/JSONPath interpreter.

## Global Constraints

Use synthetic local fixtures only. Keep manual import previews and confirmation, existing storage, and the [approved behavior and limits](../specs/2026-12-05-subscription-management-rss-rules-design.md). No source scripts, WebView, login, cookies, or background updates. No branch switch, commit, push, or changes to files owned by another writer.

---

### Task 1: Manage subscription definitions

**Files:** `lib/domain/source_subscription.dart`, the subscription methods in `lib/data/app_repository.dart`, `lib/ui/components/source_subscription_sheet.dart`; add a dedicated edit dialog if useful; add `test/source_subscription_management_test.dart`. Keep the sheet’s existing constructor and manual fetch handoff.

- [ ] Write repository tests for create, duplicate, edit with stable ID/flags, delete by selected ID, and stable renumbering. In widget tests, assert `find.text('新增订阅')` from a fresh sheet, cancel a proposed deletion, then confirm it and read the records back from the real in-memory repository. Track requests with MockClient and assert `expect(requests, isEmpty)` for all management actions.
- [ ] Run `flutter test --no-pub test/source_subscription_management_test.dart` to observe the missing entry point. Then add the UI and transactional repository operations. For reset use the persisted `customOrder` ordering, preserving ties in prior persisted order, then write `index + 1` for each row. Valid URL comparison excludes fragments and credentials and preserves queries. Confirm deletions and never edit previously imported content.
- [ ] Run `flutter test --no-pub test/source_subscription_management_test.dart test/source_subscription_test.dart test/source_subscription_manual_test.dart`; expect ordinary import and manual fetch assertions to remain green.

### Task 2: Store and evaluate declarative RSS rules

**Files:** `lib/domain/rss_source_definition.dart`, `lib/services/rss_feed.dart` and a focused `lib/services/rss_rule_runtime.dart` if needed; `test/rss_rule_feed_test.dart`, `test/rss_source_importer_test.dart`. No repository or screen changes in this task.

**Interface consumed by the reader:**

```dart
// RssSourceDefinition adds usesRules: bool and ruleContent: String.
// RssFeedCategory has title: String. A category is bound to one definition.
// RssPageCursor is opaque to the caller; it is returned by RssFeed.nextPage.
// RssItem adds published: String and retains link, title and summary.
List<RssFeedCategory> categories(RssSourceDefinition source);
Future<RssFeed> load(Uri uri, {Future<void>? abortTrigger});
Future<RssFeed> loadSource(RssSourceDefinition source, {
  RssFeedCategory? category, RssPageCursor? cursor, Future<void>? abortTrigger,
});
Future<String> loadArticle(RssSourceDefinition source, RssItem item, {
  Future<void>? abortTrigger,
});
```

- [ ] Start with a rule import round-trip assertion such as `expect(definition.toJson()['ruleArticles'], '-@CSS:article')`. Use MockClient to exercise relative links from a nested page, HTML and JSON parsing, `ruleNextPage` links and `PAGE`, duplicates, redirected loops, and explicit plaintext article fetch. Check that impossible origin changes do not reach the client and script-based declarations fail visibly.
- [ ] Run `flutter test --no-pub test/rss_source_importer_test.dart` to see the import lose the rules. Then round-trip the approved rule fields, use fresh bounded interpreter state for each page or article, and use same-origin transport for all requests. Keep category text inert; a cursor records only this source/category, seen links, page index and seen item count. Stop at 10 pages or 100 articles.
- [ ] Run `flutter test --no-pub test/rss_rule_feed_test.dart test/rss_source_importer_test.dart test/rss_feed_test.dart`.

### Task 3: Connect the RSS reader

**Files:** `lib/ui/components/rss_feed_sheet.dart`, `lib/ui/components/rss_source_import_dialog.dart`, `test/rss_source_ui_test.dart`. Consume Task 2’s interface; do not add another HTTP client.

- [ ] Extend the widget fixture with two categories and pages and assert no requests on storage/selection. Select one category and assert `expect(requested, [Uri.parse('https://fixture.invalid/news/1')])` after «读取»; then check one added request per next page and article, no request after switching to a hand-filled address, and a clear cancelled state. Run `flutter test --no-pub test/rss_source_ui_test.dart` to see a missing category/list action.
- [ ] Connect the saved definition, category and cursor to the sheet. Show dates/summaries as text, a «下一页» action only for a valid cursor, and «读取正文» only when a nonempty link and rule are available. Release active work on close and preserve previous rows when further retrieval fails. Show the supported rule mode in import previews without evaluating it.
- [ ] Re-run `flutter test --no-pub test/rss_source_ui_test.dart test/source_subscription_manual_test.dart`.

### Task 4: Bound response-body cancellation and verify

**Files:** `lib/services/source_runtime/source_transport.dart` and `test/source_transport_test.dart` for shared cancellation; update the migration status and compatibility matrix with results.

- [x] Use a `MockClient.streaming` body that never completes, and assert typed cancellation or timeout and that its stream subscription is cancelled. Run the new tests before applying the fix.
- [x] Race the capped byte collector against the same abort future used to send the request, and cancel the iterator even if the client does not honour the signal. Keep redirect checks, stop status classification and the current transport policy. The transport, URL import, retry and address-policy suite passed 46 tests.
- [ ] Run the Flutter source/RSS and repository regressions, `flutter analyze --no-pub`, and `flutter build web --no-pub --no-web-resources-cdn`. Use the desktop preview with synthetic responses to exercise the two user workflows at phone width. Document confirmed behavior and actual exceptions; do not claim live-source or native verification.
