# Regression checks

## Token 失效与只读回退

```sh
python3 tests/check-reply-submission.py
```

`TokenReadTests` 使用生产 API 客户端、个人资料模型和回复读取策略，全部请求由本地 URLProtocol 夹具截获，不读取真实凭证、不访问 V2EX、不真实发帖。覆盖空 Token 零请求、Bearer 传递、401 明确提示失效/重新生成、403 权限或访问限制、公开接口不误报 PAT、429、失败信封与解码错误不回显响应正文；还覆盖资料回退保留失效警告、更换新 Token 清除警告、同账号刷新保留内容、账号切换迟到响应、取消、分页缺页连续前缀、400 条上限及公开回复空/失败的降级提示。

独立 Swift runner 同时编译生产 `TopicDetailViewModel`，以 `tests/fixtures/TopicReadStores.swift` 的内存存储适配器验证降级不覆盖更完整缓存、不更新快照时间，以及新 Token 恢复。两个页面模型/缓存集成测试仅在 `SWIFT_PACKAGE` 下运行，不操作真实磁盘缓存。提交后读取用例先确认一次 Cookie POST 成功，再让 PAT GET 返回 401，并重试读取；断言整个流程仍只有一次 POST。这些测试不等于 SwiftUI 真机操作、真实服务可用性或完整 App 构建。

设备验收：
1. 设置中已保存 Token 显示“已配置”，不承诺持续有效。失效 Token 的 401 应在资料页和回复列表明确说明“已失效或被撤销，请重新生成”，不能再笼统提示填写 Token 或网络不可用。
2. 已有网页登录用户名时，公开资料回退可展示资料，但必须保留 Token 失效警告。回复降级可显示公开回复/已有缓存，并提示可能缺少刚发表的内容；非空列表也应看得到警告和“重试读取”。
3. 在 V2EX 生成新 Token 后，到应用设置“保存并验证”，再重试资料和回复读取：成功后旧警告消失。403、限流和网络错误不能被误称为 Token 过期。
4. 已确认发表成功的回复不要重发；列表重试不能再次提交、恢复已清除的草稿或清除网页登录。验证发送行为时只使用本来就打算发表的内容。

本机 Xcode 16.2 的完整构建受既有 iOS 26 图标资源及 `FoundationModels` SDK 依赖阻塞；独立 runner 的通过不代表完整 iOS App 已通过构建或真机验收。

## 网页登录

```sh
python3 tests/check-reply-submission.py
python3 tests/check-web-login-ui.py --device <iOS-simulator-uuid>
./android/gradlew -p android --no-daemon testDebugUnitTest assembleDebug lintDebug
```

Swift runner 包含 `WebLoginTests`；Android 包含 `BrowserLoginEvidenceTest`、`WebLoginBrowserStateTest` 和现有 verifier 测试。覆盖同址 `/signin`、设置页确认、导航账号不依赖旧 CSS class、正文作者不能冒充账号、2FA/挑战/错误响应、同源边界、账号变化、导航代次、关闭后迟到回调及有限次检测。

`check-web-login-ui.py` 需要 Xcode、xcodegen 和 iOS 18+ 模拟器。它用生产 `WebLoginView` / `WebLoginState` 编译独立测试壳，访问本机 loopback 合成页面：同址 DOM 更新后保存一次并关闭、已有登录会话、挑战页、2FA、HTTP 错误、账号改变、正文作者冒充。不会访问 V2EX、读取真实凭据或发帖。工程与构建文件位于临时目录（设置了 `CLAUDE_JOB_DIR` 时使用其 `tmp`）。它不等于完整 App 或真实 Cloudflare 验收；Android JVM 测试也不等于 WebView 设备测试。

设备验收时，用自己的账号完成一次有意的网页登录：

1. 正常登录后应自动返回 App，账号正确；退出并重开确认页，不应出现旧回调保存。
2. 需要验证码或两步验证时，页面保持可操作，完成前不能显示已登录。
3. 网页已经登录却未返回时，两端都点“重新确认”（Android 位于标题栏下方）；它保留当前 WebView 和 Cookie，只读 GET `/settings`，不重发登录 POST。特别检查仍停留在 `/signin`、尚未识别导航账号的场景。Android 的“刷新”仍只重载网页，不能代替确认；未完成登录或 2FA 时点确认也不能保存会话。
4. 网络断开、挑战或账号不一致时应保留浏览器并显示原因，不写入半登录会话。
5. 不要为了测试主动触发限流，不要在反馈中附带 Cookie、密码、验证码或私人抓包。

## Reply submission

```sh
python3 tests/check-reply-submission.py
```

Requires macOS 14+ with a Swift 5.9+ toolchain. Runs `ReplySubmissionTests` and `NodeFollowingTests` in a temporary Swift package, copying the production networking, HTML parser, and models without modifying their implementation. This lets networking tests run on Xcode versions that cannot build the app's iOS 26 `FoundationModels` dependency. It does not replace a full iOS build or UI test.

Covers form-scoped tokens, form encoding, cookie/header consistency, explicit server errors, authentication/challenges, pagination, new-reply confirmation, unconfirmed outcomes, and at most one POST per action. All HTTP responses are local URLProtocol fixtures; no real replies are posted. The tests also belong to the app's normal XCTest target. For an end-to-end check, use a reply you intended to post, confirm it appears on the website, and check that the app clears the draft only after confirmation. An unconfirmed result must preserve the draft and offer a website link rather than encourage immediate resubmission.

## Imgur upload, cursor insertion and reply images

```sh
python3 tests/check-reply-submission.py
cd android
./gradlew testDebugUnitTest assembleDebug lintDebug
```

Swift's runner includes `ImageContentTests`, `ImageInsertionTests`, `ImageUploadLifecycleTests`, `ImgurUploadTests`, and `UploadImagePreparationTests`. Android's JVM suite includes `ImageContentTest`, `ImageTextInsertionTest`, `ImageUploadCoordinatorTest`, `UploadImageContainerTest`, and `ImgurUploadServiceTest`. Requests use URLProtocol/MockWebServer fixtures; tests never upload personal photos or send credentials to Imgur. Synthetic Swift image fixtures cover small transparent PNGs, orientation, downsampling, removal of GPS metadata, animated GIF rejection, and input-size checks. Android bitmap preparation requires device/emulator acceptance in addition to compilation; JVM tests do not exercise Android's bitmap decoder.

Coverage includes nested HTML images, mixed text/image anchors, quotes/lists, multiple images, standalone raw Imgur URLs, code/escaped HTML exclusions, cursor insertion/selection replacement, surrogate pairs, current-text preservation, duplicate clicks, cancellation and stale results after leaving and returning. HTTP tests verify multipart and Client-ID, no inherited V2EX cookies/tokens/interceptors, invalid raw URLs, malformed responses, status failures, cancellation and no redirect/retry (including Android's 503 + Retry-After follow-up).

For native iOS editor and picker lifecycle checks, with Xcode, xcodegen and an iOS 18+ simulator:

```sh
python3 tests/check-image-upload-ui.py --device <simulator-uuid>
```

This isolated test app compiles the production upload/selection components with fixture settings/theme and an in-memory transport. It checks both TextField and TextEditor caret behavior, continued typing while an upload is pending, insertion and subsequent caret position, plus system photo-picker cancellation preserving the context and caret. It does **not** build the full app, verify iOS 26 visuals, or contact Imgur. Generated projects/builds are temporary (under `CLAUDE_JOB_DIR/tmp` when set).

### On-device acceptance (both platforms)

1. Open Settings → 图片上传, save your own Imgur **Client ID** (not Client Secret). Clear it and tap the upload icon from a reply and the new-topic “格式” toolbar: configuration should open without losing text or selection. Saving configuration must not upload automatically.
2. Confirm the public-upload notice, then select one **non-sensitive** static JPEG/PNG/HEIC. Cancelling the notice or picker must leave the draft unchanged. No full-library permission is required. Test small PNGs, transparent PNGs, rotated JPEGs and HEIC conversion; unsupported/animated or oversized input must produce an error without insertion. Outputs are re-encoded, at most 4096px on the longest edge and 10 MiB (input at most 40 MiB).
3. In `甲乙😀丙丁`, place the cursor in the middle (also test selecting text). Successful upload must replace only that selection with exactly `\nhttps://i.imgur.com/<id>.<extension>\n`, without Markdown syntax. Existing newlines are preserved. The caret must move past the final newline and the draft must survive reopening.
4. While uploading, continue typing/moving the cursor, including Chinese IME composition. Completion must use the latest text/selection, never restore an old snapshot. Repeated upload taps must not create extra requests; send/publish remains unavailable until the operation ends. Check @mention completion and existing format buttons afterward.
5. Leave the editor, switch drafts/topics/accounts, or rotate Android during an upload. Late results must not modify another/new editor. Failure/cancellation must retain the draft and must not claim that a potentially uploaded remote image was deleted. Configuration changes and local draft deletion do not delete Imgur images.
6. Read an intended test reply containing a standalone raw URL and existing replies with nested image HTML, multiple images, quotes/lists, and mentions. Image ordering and text styles should be preserved. iOS opens the existing native preview; Android opens the original image URL. A descriptive link, inline/code-block URL or escaped HTML example must remain text. Test a failed image load and the original-image fallback.

Real upload acceptance requires your own Client ID and intentional, non-sensitive images. An upload can already be publicly accessible **before** posting the draft. Automated passing tests are not a claim of real Imgur service availability, full iOS 26 application validation, or Android photo-picker/bitmap runtime validation.

## Moderation

Run from the repository root:

```sh
python3 tests/check-member-block.py
python3 tests/check-block-store.py
```

These compile the production parser/request flow and store declarations with isolated transport/persistence adapters. They do not use a real account or change a website blacklist. Coverage includes missing user profiles (404), distinguishing failures from an empty list, confirmation before changing state, ignoring legacy local rules, login requirements, account-specific caches, and late responses after an account switch.

## Simulator response replay

Debug simulator builds support `-moderationReplay /absolute/path/scenario.json`. This opens the moderation screen and runs the normal list-reading flow against captured HTTP response bodies. It supplies an in-memory test session, does not write Keychain credentials, and intercepts all V2EX client requests. Requests without captured responses fail with 503, so no block/unblock request reaches the real website. This code is excluded from device and Release builds.

The scenario format is:

```json
{
  "account": "fixture-account",
  "responses": [
    {"path": "/", "status": 200, "body": "<script>const blocked = [7,42];</script>"},
    {"path": "/api/members/show.json?id=7", "status": 200, "body": "{\"id\":7,\"username\":\"example\"}"},
    {"path": "/api/members/show.json?id=42", "status": 404, "body": "{\"status\":\"error\",\"message\":\"Object Not Found\"}"}
  ]
}
```

Keep personal captures outside the repository and omit credentials. The homepage fixture can retain only the `blocked` script needed by the parser. Response replay verifies UI and parsing; it is not a live authenticated website test.

## Feed pagination

```sh
python3 tests/check-feed-pagination.py
python3 tests/check-topic-pages.py
```

Checks cover append/deduplication, retrying the same page after failure, refresh, cached cursors, stale responses after switching feeds, following pagination/session invalidation, public recent/node HTML templates, and end-of-list detection. The parser check optionally accepts paths to public page-2 HTML captures (include `node` in node capture filenames); captures stay outside the repository.

### iOS public-feed refresh

`python3 tests/check-reply-submission.py` also runs `FollowingTests` against the production client and `HomeViewModel`. Public-feed cases verify unique cache-busting URLs, explicit cache bypass headers/policy, preservation of tab/page parameters, repeated R2 refresh within one model, and pagination reset after refreshing All. Failed refreshes retain previous rows and an error; a subsequent successful refresh replaces rows and clears the error. These use URLProtocol fixtures rather than waiting several hours or accessing a real account.

Delayed URLProtocol responses also cover an ordinary same-feed load during refresh or pagination, switching away before a response arrives, a manual refresh superseding pagination, stale refresh callbacks, duplicate manual refreshes, cancellation/retry, and success timestamps. These demonstrate the model race independently of the live website: a same-feed cache read must not invalidate an active refresh. Row comparisons include fields and ordering, not only topic IDs.

Manual refresh runs in an independent main-actor task and the caller awaits completion. Cancelling SwiftUI's pull-to-refresh callback must not cancel that request, including when the callback was already cancelled before entering the model. Tests cover caller cancellation before/during the request, a concurrent button action, feed/account changes, and transport cancellation. Ordinary load-task cancellation and real transport cancellation still retain old rows without recording success; stale responses still cannot cross feed/account boundaries. This tests the cancellation boundary, not why SwiftUI cancels a callback on a particular device.

On device, pull to refresh R2, open a topic and return, switch tabs and return, background/foreground the app, then pull again after extended use without force-quitting. Refresh results and the last successful fetch time appear only in a non-interactive overlay for three seconds, then fade out over 0.3 seconds (no animation with Reduce Motion). They no longer reserve space above the rows. Cache reads, failures, cancellations and discarded responses must not advance the successful-fetch time. On a failed or cancelled refresh, check that the persistent error card still offers Retry for both empty and retained lists after the toast disappears. A successful identical response is labeled as unchanged; it is not a claim about when the website itself last updated. The presentation change does not alter the refresh task or cancellation boundary; the existing concurrent manual-action regressions remain in place.

Feedback tests cover changed/unchanged responses, coalesced loading transitions, unchanged cached state, idle/loading suppression, failure timestamps, failure/cancellation retry without an error string, success clearing the retry fallback, and distinct timer identities. On device, also refresh twice within three seconds, switch feeds during a toast, and open a topic during a request: stale timers must not dismiss newer feedback, and feedback must not reappear on returning from another page. The standalone tests verify feedback derivation, not SwiftUI timers or animations.

### Compact, scroll-responsive home tabs

Both platforms use natural-width flow layout with at most three rows. Configuration order is read left-to-right within each row, then top-to-bottom, without sorting or changing the saved configuration. Chips keep their full titles and existing selected colors. Minimum chip height is 36pt/dp, with 2pt/dp row spacing and 2pt/dp padding above/below; three normal rows occupy 116pt/dp instead of the previous 144pt iOS / 154dp Android grid. Fewer chips can use fewer rows. If the content cannot fit three rows at the viewport width, the scrollable canvas widens just enough to fit them without squeezing labels. A single label wider than the viewport remains horizontally scrollable rather than truncated.

iOS uses continuous scroll-driven progress instead of threshold switching. Every 160pt of forward/backward topic-list scrolling moves the header through its full collapse/expansion range, clamped to 0...1. Reverse scrolling reveals it immediately even far down a feed; this is accumulated scroll displacement, not an absolute distance-from-top mapping. Holding a finger still leaves progress unchanged. During dragging and deceleration there is no independent animation timeline. On the idle scroll phase, a partial header snaps to the nearer endpoint over about 120ms (below 0.5 expands; 0.5 or above collapses). Touching again interrupts the snap at its current displayed progress. Reduce Motion makes the idle snap immediate. Offset zero or pull overscroll always fully expands and cancels any snap.

Each feed retains independent progress and scroll state; hidden pages cannot drive the active header. Feed switches and leaving Home cancel pending snaps; activating a feed again settles any retained partial progress. Rotation/inset changes rebase the offset sample without driving progress; invalid samples are ignored. iOS observes the selected feed's scroll view, including Hacker News. The refresh callback, cancellation boundary, and toast derivation/timer are unchanged; the toast remains a non-interactive overlay above the topic rows.

Both fixed-row rails remain mounted with independent horizontal positions. Natural chip sizes and arrangements use the existing Layout caches. Selection, configuration and viewport-width changes update/reposition both rails; progress never triggers scrollTo. GeometryReader supplies static widths and intrinsic rail heights without measurement-to-state writes. The list always uses the collapsed viewport's fixed size. A visualEffect translation moves it down for the expanded header; the outer container clips the extra bottom area, and the opaque list clips the lower expanded rows at its moving top edge. A fixed bottom content margin reserves that clipped area so the final topic remains reachable even when fully expanded. Rail opacity follows progress. There is no changing height proposal, safe-area inset, layout animation, or chip reflow during scrolling or snapping. Only the small presentation modifiers observe progress, not HomeView or the topic rows. The inactive rail is excluded from hit testing and accessibility.

Android is unchanged: it retains 120dp/8dp hysteresis, approximately 220ms transitions, cached arrangements and snapshotFlow Boolean deduplication. Its first-visible-item rule and system animation-scale behavior also remain intact. This iOS experiment is a single commit on top of `eef708c`; reverting only that experiment commit restores the previous two-state implementation and its tests.

Swift and Android geometry tests still cover natural widths, configuration order, all 15 chips, overflow, long titles, sparse input, variable heights and cache invalidation. iOS state tests now cover per-pixel continuous progress, reverse scrolling deep in a feed, top/overscroll, resize rebasing, invalid samples, stationary holds, nearest-endpoint snapping, Reduce Motion, snap interruption and independent feeds. Android retains its threshold tests.

For an isolated production iOS header check (requires an iOS 18+ simulator SDK):

```sh
python3 tests/check-home-node-presentation.py
# Optional: provide a booted disposable simulator to exercise scrolling and snapping.
python3 tests/check-home-node-presentation.py --device <simulator-uuid>
```

The script extracts the production container, rail/layout expressions, state implementation and scroll-edge compatibility wrappers, uses stub feed/theme/chip dependencies and synthetic topic rows inside a TabView, and builds a temporary simulator app. A NavigationStack and the application's inherited soft scroll-edge policy surround the fixture. Source checks require the top-only override on the home container. With an iOS 26+ SDK and runtime, native assertions verify that both rails and the topic list hide their top edge effects while the topic list retains its bottom effect, in expanded and collapsed states. Older SDKs use API stand-ins solely to compile the production availability wrappers, and print an explicit SKIP for the native assertions; this is not iOS 26 rendering coverage. It never runs the full application or accesses an account. With `--device`, it drives the actual UIScrollView offsets forward/backward in 4pt steps, verifies progress and visual translation after each sample, holds midway, tests idle snaps and interruption, and checks that viewport size/insets and both rails' content geometry/offsets remain fixed. It also verifies topic hit testing, selection at the end, reordered tabs, width changes, returning to the top, a single-tab configuration and final-row visibility with an expanded presentation at the bottom limit. It uninstalls the test bundle afterwards. Use a disposable simulator without another copy of that test bundle; the script neither boots nor deletes the supplied simulator.

On the local iOS 18.3 simulator, after warm-up, 80 forward/reverse samples plus holds and snaps produced zero arrangement solves, chip measurements, chip placement passes, parent body evaluations and scrollTo requests. The normal header visually occupied 116pt down to 40pt while the list viewport stayed fixed. An initial ordinary offset modifier caused fractional-pixel viewport size changes; visualEffect translation removed those changes. These checks verify fixed geometry and bounded work, not device FPS or iOS 26 navigation/gesture behavior. The fixture drives offsets and explicitly exercises idle snap logic, not a physical finger gesture. A full app build and device validation remain necessary.

On device, check small/large phones, landscape, larger text, one tab, all 15 tabs, `问与答`, mixed long/short names, and a title wider than the screen. Edit/reorder/remove the selected tab, swipe between feeds at different list offsets, and open a topic then return. Slowly scroll a few pixels, hold without lifting, reverse direction while deep in the feed, stop on either side of halfway, touch again during a snap, and fling up/down. Tap the status bar to return to the top and pull to refresh: the header must be fully expanded at the top without affecting refresh cancellation isolation. Check the bottommost topics and pagination with both expanded and collapsed headers, since the fixed oversized viewport is clipped rather than resized. Ensure no row overlap, blank strip or title truncation; selection and the edit control must remain reachable. Horizontal rail positions must survive progress changes. Check Reduce Motion and VoiceOver: only the active rail should receive touches or accessibility focus. The confirmed refresh toast remains above the rows. Android retains its existing behavior.

#### First-row blur: regression investigation

Device testing rejected the `69c13d5` endpoint translation/clipping workaround: the first row was unchanged. That workaround and its spatial-isolation assertions are reverted; zero-opacity glass overlap is no longer the working explanation.

| Revision | Expanded endpoint rendering |
| --- | --- |
| `254b0e6`, before the two-rail optimization | One chip rail inside `topSafeAreaBar`; no rail-level crossfade. |
| `eef708c` / rebased `86869cf` | Two fixed-size rails with 1/0 opacity and outer clipping, still inside `topSafeAreaBar`. |
| `cf27c3d` / rebased `c96444c` | Removes `topSafeAreaBar`; places the rails inside a normal GeometryReader container. Only the topic page receives a visualEffect translation. The inherited `.soft` top scroll-edge policy remains enabled. |

Chip typography/materials and the app-level edge policy did not change across this range. Neither performance commit introduced drawingGroup/compositingGroup. At the expanded endpoint, alpha is exactly 1/0, not a residual snap fraction. The differentiating change most consistent with a first-row-only blur is the loss of the safe-area bar's scroll-edge integration, rather than text rasterization or the list's translation itself. Apple documents that [safeAreaBar adjusts scroll-edge effects](https://developer.apple.com/documentation/swiftui/view/safeareabar(edge:alignment:spacing:content:)) and that [the soft edge is a blurred boundary](https://developer.apple.com/documentation/swiftui/scrolledgeeffectstyle/soft). This is a code-supported diagnosis, not a local iOS 26 A/B reproduction.

The replacement correction applies `scrollEdgeEffectHidden(true, for: .top)` only to the home container, covering both rails and topic pages. It leaves bottom/horizontal effects, the app-wide policy and other screens untouched. It does not restore an animated safe-area inset or change the fixed layout, opacity curve, list translation, cached rails, 160pt travel or 120ms snap. On iOS 18 the wrapper is a no-op.

On iOS 26, compare the first row with the lower two rows when fully expanded, and check the fully collapsed row. Repeat after horizontal scrolling, selection changes and returning to the top. Also verify the bottom edge under the floating tab bar and other screens still retain their effects. Native edge-property assertions and actual visual/device verification remain unexecuted on the local Xcode 16.2 / iOS 18.2 SDK; the passing iOS 18.3 geometry/performance probe does not prove that the reported blur is fixed.

Local OSLog events in subsystem `com.vibe.v2ex`, category `feed-refresh`, correlate refresh source, HTTP start/status, parsed count, and commit/discard outcome using request IDs. They contain no account data, cookies, tokens or response bodies, and are not uploaded. A full IPA build and device UI validation are still required; the standalone tests do not exercise SwiftUI's refresh gesture or reproduce the reported hours-long behavior.

## Website notification read state

```sh
python3 tests/check-notification-sync.py
```

Uses the production counter parser, request sequence and view model with an isolated transport. Verifies account checks before marking, homepage-only refresh, website counter import, acknowledgement followed by verification, failure preservation, missing sessions, and stale results after logout. No real notification is changed by this test. V2EX exposes an account-wide unread counter; the app does not invent individual read flags or persist local seen IDs.
