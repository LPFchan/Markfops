# Markfops Status

This document tracks current operational truth.
Update it when the project's real state changes.
Do not use it as a transcript or a scratchpad.

## Snapshot

- Last updated: 2026-12-26
- Overall posture: `active`
- Current focus: formatted mode is editable through the source map (`DEC-20260910-001`); slices 4a through 5d landed; next is the morph tuning pass and the formatted-mode gap list
- Highest-priority blocker: none; the public `1.3.2` DMG and Sparkle update are verified
- Next operator decision needed: judge the heading morph, list continuation, and the fence reveal by eye in the 2026-09-11 build
- Related decisions: `DEC-20260409-001`, `DEC-20260409-002`, `DEC-20260409-003`, `DEC-20260410-001`, `DEC-20260909-001`, `DEC-20260909-002`, `DEC-20260910-001`

## Current State Summary

Markfops is a working native macOS Markdown app with XcodeGen project generation, GitHub Actions build and release workflows, Sparkle publishing assets, and a meaningful research corpus for a future native WYSIWYG engine. Each document window now owns its own tabs, while an app-level coordinator routes external files, tab transfers, close handling, and recovery across windows. External Markdown files join the most recently active window, and reopening a file focuses its existing tab instead of creating another copy. Existing scenes accept Finder and Dock file events, simultaneous scene creation cannot bind multiple windows to the same tab catalog, and file-open focus requests survive SwiftUI window creation. A cold Finder launch explicitly presents the requested document window, preserves restored tabs when SwiftUI discards its transient startup scene, and deduplicates every in-flight scene request until the window registers. Build and release workflows exercise this exact cold-launch path with isolated recovery data. Each window keeps a file watcher only for its active document; inactive documents are checked and reloaded when selected. Multi-file opens load every requested document before selecting the final tab, preventing watcher and rendering churn from exhausting the process file-descriptor limit. The active document's table of contents opens by default in the sidebar. Each document keeps its content scroll position across tab switches. Manually scrolling the sidebar pauses table-of-contents following until the user scrolls the content again, including within the same heading, while restoration and heading-jump animations do not resume following. The automatic table-of-contents animation ignores requests that are already at their live target and eases into its destination with a critically damped final approach and settles only when close to the target and nearly at rest, so follow animations finish without a visible jolt and keep the main thread idle after navigation and mode switches. In edit mode, table-of-contents following uses the source position at the viewport center, so wrapped lines do not make the highlighted heading drift away from the visible content. Mode switches transfer that same center source line between editor and preview, using the saved scroll percentage only when a source anchor is unavailable. Preview renders complete leading YAML frontmatter as a property table while preserving original source-line positions for editor and preview synchronization. Clicking a table-of-contents heading highlights its exact source line, including in documents containing emoji, Korean, or other text whose AppKit offsets differ from Swift character counts. Sidebar rows use cached document metadata, table-of-contents rows are derived in one pass, and each file type shares one immediately available system icon. Unvisited collapsed documents stay as plain lazy rows, while visited documents retain stable table-of-contents sections so tab switches animate their contents and restore the exact previously active heading. Multiple expanded tables of contents retain independent pinned sections while navigation stays responsive with hundreds of open documents. Compact mode lazily renders only the visible horizontal tab pills and opens centered on the active tab, so switching layouts and scrolling the strip remain responsive with the same document load. Sidebar transitions hide toolbar content before the visibility change, wait for both AppKit's layout and presented frame to reach the endpoint, then swap native-title and compact-tab ownership while hidden before fading the toolbar back in; the ownership resize cannot restart a hidden transition. Each visited tab keeps its native editor and preview mounted, while unvisited tabs remain cheap and only the selected tab stays interactive, so returning to a tab preserves its live view instead of rebuilding it. Hidden native surfaces cannot take keyboard focus, while the selected editor or preview receives first-responder ownership without interrupting active text fields. The active editor and preview stay warm across mode changes, unchanged previews reuse rendered content, and hidden editors defer full-document syntax work until their text or appearance actually changes. Edit-mode syntax highlighting leaves active input-method composition untouched and repairs unsupported font runs afterward, so Korean and other writing systems remain visible and compose normally. The app-menu and Settings update controls receive the app-owned Sparkle controller directly, so both initiate a visible update check. Undo and redo history belongs to each document and survives tab or window moves, and the release workflow gates packaging on the full test suite. The release pipeline derives the bundle version from the release tag, applies the release-only entitlement needed for ad-hoc Sparkle loading, and verifies the signature, entitlement, version, and both ordinary and Finder-driven cold launches before publishing. Formatted mode gives every empty line one full line of height, keeps the lines of one paragraph at line spacing, centers text in its line, and draws a caret sized to the text rather than to the line. Enter in formatted-mode prose inserts one newline, so the caret moves one line down and a second Enter starts a new paragraph; the empty last line of a document, including one below a heading, sits and sizes its caret exactly where typing there lands. Version `1.3.2` is published; its public DMG passes disk-image, version, and signature checks, the release run passed the full test suite and cold Finder launch check, and its signed update is present in the live Sparkle feed. The installer uses a plain cocoa background with stable, unversioned installation wording. The app ships a real icon, an MIT license, and a README written for people downloading the app rather than building it.

## Active Phases Or Tracks

### Core App Baseline

- Goal: preserve and ship the current native Markdown editor, preview, navigation, and packaging pipeline
- Status: `in progress`
- Why this matters now: the current product remains the foundation that future engine work must not destabilize
- Current work: maintain the existing app structure, tests, release workflows, and Sparkle assets while research and planning continue
- Exit criteria: baseline app workflows remain healthy during repo and architecture work
- Dependencies: `Markfops/`, `MarkfopsTests/`, `project.yml`, GitHub Actions
- Risks: future engine experiments could compromise Markdown fidelity or native feel if they skip the accepted constraints
- Related ids: `RSH-20260402-002`, `DEC-20260409-002`

### Native WYSIWYG Engine Research And Framing

- Goal: turn the accepted native-reader direction into shipped engine slices
- Status: `in progress`
- Why this matters now: the repo has enough accepted research to move from exploration toward execution
- Current work: slices 1 through 4b landed (source map, native reader, morph, source-mapped typing with cursor-local syntax reveal, cursor carried across the morph). Slices 4c through 5a animated the caret reveal, the wrap commands, and heading changes; 5b sized empty lines and revealed fences and quote markers; 5c made lists editable (Enter continues, backspace removes markers)
- Exit criteria: writing in formatted mode is safe and feels right, the morph feels right, and a release ships both
- Dependencies: `RSH-20260402-007` through `RSH-20260402-013`, `RSH-20260909-001`
- Risks: the operator's first look at the morph produced two fixes the tests had missed, so more may follow; formatted mode still shows tables and HTML as raw source, has no code highlighting
- Related ids: `DEC-20260409-002`, `DEC-20260409-003`, `DEC-20260909-001`, `RSH-20260909-001`, `IBX-20260409-001`, `IBX-20260409-002`, `IBX-20260409-003`, `IBX-20260409-004`

## Recent Changes To Project Reality

- Date: 2026-12-26
  - Change: `1.3.2` shipped with its public DMG and signed Sparkle update verified: Command-W in a document window closes only the active tab on macOS 15; the auxiliary-window handler recognizes document windows through the coordinator's registered windows instead of their frame autosave names
  - Why it matters: SwiftUI on macOS 15 replaces the autosave name, so Command-W closed the whole window without a save prompt, quit the app, and left an empty saved session
  - Related ids: none

- Date: 2026-12-26
  - Change: `1.3.2` shipped this fix: a formatted-mode rebuild during an input-method composition (appearance, font size, or an outside file change) puts the unfinished syllable back at the same source position, still composing
  - Why it matters: the rebuild dropped the syllable from the view until the next keystroke
  - Related ids: `DEC-20260910-001`

- Date: 2026-12-26
  - Change: `1.3.1` shipped with its public DMG and signed Sparkle update verified: formatted mode reads an empty `-` right under text as a list item instead of a heading underline, ends an underlined heading at its underline, styles each composed syllable after the line it is on, and draws a rule under each of several consecutive headings; every line of paragraph, list, and quote text has one height, and gaps come only from empty lines, headings, breaks, and panels
  - Why it matters: starting a list under a line of text turned that line and the next item into headings, Korean input showed a heading-sized syllable, and line pitch changed from block to block
  - Related ids: `DEC-20260910-001`

- Date: 2026-12-26
  - Change: `1.3.0` shipped with its public DMG and signed Sparkle update verified: Command-plus and Command-minus resize formatted mode together with edit mode, and Tab and Shift-Tab change the depth of list items in both; an indented bullet with nothing after it counts as a nested item instead of a heading underline
  - Why it matters: formatted mode ignored the font size, Command-Shift-equals did nothing, and lists could only be nested by typing spaces
  - Related ids: `DEC-20260910-001`

- Date: 2026-12-03
  - Change: `1.2.4` shipped the edit-mode deletion redraw fix (`MarkdownNSTextView.viewWillDraw()` fills pending TextKit 1 layout holes inside the visible viewport before `draw(_:)` starts) with its public DMG and signed Sparkle update verified
  - Why it matters: deleting a wrapped multi-line selection near the bottom of a document no longer leaves stale highlighted lines or a top blank gap until the user scrolls
  - Related ids: none

- Date: 2026-11-16
  - Change: `1.2.3` shipped these caret fixes: Enter in formatted-mode prose writes one newline instead of a blank line; the empty last line after a final newline no longer keeps the paragraph gap above it, takes paragraph size below a heading or thematic break, and revealed list and quote markers no longer add a gap inside a soft-broken paragraph
  - Why it matters: the operator saw Enter jump the caret two lines and the caret sit 1.5 lines below text that then snapped to 1 line when typing; they chose the single-newline Enter, accepting that other Markdown renderers join single-newline lines into one paragraph
  - Related ids: `DEC-20260910-001`

- Date: 2026-11-06
  - Change: `1.2.2` shipped formatted-mode line fixes (empty lines are one full line tall, soft-broken lines lose the paragraph gap, text is centered in its line, and the caret is about 1.2 times the font's own line height) and dirty documents staying open when saving is cancelled; the first switch to formatted mode now lands on the editor's center line
  - Why it matters: the operator found empty lines nearly collapsed and the caret towering over text; they approved the result by eye, which settles the open empty-line height judgment
  - Related ids: `DEC-20260910-001`

- Date: 2026-09-26
  - Change: `1.2.0` shipped editable formatted mode (the native reader with in-place syntax reveal and the edit/formatted morph) and the list, quote, window, and session fixes, with the signed DMG and Sparkle update published publicly
  - Why it matters: existing users are offered formatted editing through Sparkle, replacing the read-only preview of `1.1.2`
  - Related ids: `DEC-20260910-001`

- Date: 2026-09-26
  - Change: opening files no longer leaves hidden duplicate windows behind, and quitting keeps the saved tabs; formatted mode renders code blocks and later paragraphs inside list items, hangs list text on the item indent, and indents nested items
  - Why it matters: after a cold launch with files, hidden copies of the document window made every mode switch land on the wrong section, and the recovery file was saved empty on every quit
  - Related ids: `DEC-20260910-001`

- Date: 2026-09-11
  - Change: undo and find work in formatted mode, and a list item's marker reveals under the cursor like a heading's hashes
  - Why it matters: the operator's third session in formatted mode found Command-Z and Command-F dead and bullets that would not show their syntax
  - Related ids: `DEC-20260910-001`

- Date: 2026-09-11
  - Change: in formatted mode, backspace over a bullet removes the marker and Enter continues lists and quotes with the next marker, both animated; the tracked Xcode project file is regenerated so a checkout builds again
  - Why it matters: the operator typed `- ` and could not delete it; lists were the last everyday block that could not be edited in place
  - Related ids: `DEC-20260910-001`

- Date: 2026-09-11
  - Change: heading commands work in formatted mode and animate (text crossfades, prefix fades, paragraphs below slide); a Paragraph command turns a heading back; empty lines are a full line tall without widening block gaps; fences and quote markers reveal around the cursor
  - Why it matters: the operator's second session in formatted mode reported snapping headings, a stub cursor on empty lines, and hidden fences
  - Related ids: `DEC-20260910-001`

- Date: 2026-09-10
  - Change: syntax revealed around the caret now fades in and out while the neighbouring glyphs slide; Command-B and the other wrap commands toggle off when already inside their construct and animate their delimiters and restyled text into place
  - Why it matters: both came from the operator's first session typing in formatted mode
  - Related ids: `DEC-20260910-001`

- Date: 2026-09-10
  - Change: the text cursor crosses a mode switch with keyboard focus, revealed syntax morphs like other characters, and Command-B and Command-I work in formatted mode; the inline-code capsule no longer swallows the following space
  - Why it matters: switching modes mid-sentence and continuing to type now works in both directions
  - Related ids: `DEC-20260910-001`

- Date: 2026-09-10
  - Change: formatted mode accepts typing; every edit routes through the source map to the exact Markdown range via the editor's change path, syntax reveals around the caret, Enter starts a paragraph in prose, and composition commits once
  - Why it matters: the March feature is back without its failure mode; the displayed text never becomes the source
  - Related ids: `DEC-20260910-001`

- Date: 2026-09-10
  - Change: the operator accepted `DEC-20260910-001`: formatted mode becomes editable again, with edits routed through the source map, Typora-style syntax reveal at the cursor, and the cursor carried across mode switches
  - Why it matters: this reverses the April read-only decision on the basis that removed its risk; the displayed text never becomes the source
  - Related ids: `DEC-20260910-001`

- Date: 2026-09-10
  - Change: the mode morph now uses explicit Core Animation animations and starts inside the overlay's layout pass; empty source lines in formatted mode collapse instead of reading as a full body line
  - Why it matters: the first build snapped straight to the end state because freshly added layers get no implicit animation, flashed an empty canvas for one frame on the way into formatted mode, and left oversized gaps between paragraphs; a container-level test now checks that glyph layers are mid-travel after a switch
  - Related ids: `RSH-20260909-001`

- Date: 2026-09-09
  - Change: switching between edit and formatted mode now morphs every visible glyph between the two layouts with Core Animation, with per-word grouping beyond 1,500 paired characters and an instant fallback for Reduce Motion
  - Why it matters: this is the continuity the April research program set out to achieve, done with measured positions instead of an interpolating font
  - Related ids: `RSH-20260909-001`, `DEC-20260909-001`

- Date: 2026-09-09
  - Change: formatted mode became a native text view built from the source map; the WebKit preview, its bridge, and the HTML source-line and heading-id decoration were removed, and HTML now serves PDF export only
  - Why it matters: editor and reader share one text engine, so scroll sync is a source-offset lookup and the morph can pair characters directly; tables, images, code highlighting, find, and heading commands in formatted mode are open gaps
  - Related ids: `DEC-20260909-002`

- Date: 2026-09-09
  - Change: the operator decided the reader view will become native text, and the engine plan was reshaped into three visible slices
  - Why it matters: the two-engine coordination problems that stalled the April research are removed rather than bridged, and the first slice is small enough to start
  - Related ids: `DEC-20260909-001`

- Date: 2026-09-09
  - Change: a throwaway spike under `spikes/torph-glyph-morph/` reproduced torph-style text morphing with TextKit-measured glyph positions and Core Animation layers
  - Why it matters: the morphing research no longer depends on a font that can interpolate between monospace and proportional forms; the remaining questions are character pairing through the parser and how the layer count scales to a full viewport
  - Related ids: `RSH-20260909-001`

- Date: 2026-09-02
  - Change: `1.1.2` shipped immediate cold Finder file opens with preserved restored sessions, with the signed DMG and Sparkle update published publicly
  - Why it matters: double-clicking a Markdown file no longer leaves Markfops windowless until its Dock icon is clicked, and launch recovery no longer loses or duplicates saved windows while repairing that path
  - Related ids: `LOG-20260902-143904-260902`, `LOG-20260902-144616-260902`

- Date: 2026-09-02
  - Change: `1.1.1` shipped working app-menu and Settings update controls, with the signed DMG and Sparkle update published publicly
  - Why it matters: user-initiated update checks open Sparkle instead of silently returning through SwiftUI's internal application delegate, and existing installations can receive the repair through the normal updater
  - Related ids: `LOG-20260902-043709-260902`, `LOG-20260902-045318-elease`

- Date: 2026-09-02
  - Change: `1.1.0` shipped reliable input-method composition and visible font fallback, with the signed DMG and Sparkle update published publicly
  - Why it matters: Korean and other writing systems no longer become invisible or get split apart while typing, and existing installations can receive the fix through the normal updater
  - Related ids: `LOG-20260902-040740-260902`, `LOG-20260902-041616-elease`

- Date: 2026-08-27
  - Change: `1.0.3` shipped YAML frontmatter property tables in Preview, with the signed DMG and Sparkle update published publicly
  - Why it matters: frontmatter remains visible and readable without being misinterpreted as a giant Markdown heading, and existing installations can receive the change through the normal updater
  - Related ids: `LOG-20260827-144637-260827`, `LOG-20260827-152352-elease`

- Date: 2026-08-27
  - Change: `1.0.1` shipped with launch-safe ad-hoc Sparkle signing, and the next-release DMG design now uses a solid icon-matched background with unversioned installation wording
  - Why it matters: the published app launches without an Apple Developer certificate, and future installer artwork stays consistent across version tags
  - Related ids: `LOG-20260826-235841-260826`, `LOG-20260827-001608-260827`

- Date: 2026-08-26
  - Change: the release pipeline became capable of producing an installable, updatable app, and the app gained its icon
  - Why it matters: the archived bundle previously had no usable signature and a hardcoded version, so Sparkle could never have offered an update and some macOS versions would refuse to launch it; the asset catalog was also never compiled, so the app had no icon at all
  - Related ids: `LOG-20260826-232032-eopus5`, `LOG-20260826-232746-eopus5`

- Date: 2026-08-26
  - Change: visited sidebar documents retain stable table-of-contents sections, and tab restoration keeps a valid source-derived active heading
  - Why it matters: switching tabs animates each table of contents open and closed while returning to the exact heading that was active before the switch; unvisited documents remain lightweight rows
  - Related ids: none yet

- Date: 2026-08-26
  - Change: selected editor and preview surfaces now own native keyboard focus, hidden warm surfaces reject first-responder status, and file-open activation requests wait for their SwiftUI window to register
  - Why it matters: launches and tab switches no longer leave keyboard input attached to an invisible surface, while cold Finder opens still activate the intended document window
  - Related ids: none yet

- Date: 2026-08-26
  - Change: each visited tab now retains its native editor and preview surfaces in a stable per-window detail host, including across compact-toolbar ownership changes; editor and preview caches use revision counters, and lifecycle/state signposts identify any future teardown trigger
  - Why it matters: switching tabs no longer recreates the text view or reloads the preview from scratch, and unrelated view updates no longer compare complete large-document strings
  - Related ids: none yet

- Date: 2026-04-02
  - Change: the research program added rigorous two-view scroll synchronization as a first-class objective
  - Why it matters: future architecture work now has a higher bar than simple preview parity
  - Related ids: `DEC-20260409-002`
- Date: 2026-04-03
  - Change: reference deep dives and synthesis artifacts were completed and accepted
  - Why it matters: implementation framing can begin without reopening the full archaeology pass
  - Related ids: `RSH-20260402-003` through `RSH-20260402-009`
- Date: 2026-04-09
  - Change: canonical repo truth moved to root operating surfaces and records
  - Why it matters: future work now has stable routing, provenance expectations, and durable artifact locations
  - Related ids: `DEC-20260409-001`, `LOG-20260410-230133-logmig`
- Date: 2026-04-10
  - Change: commit-backed `LOG-*` execution history replaced the legacy markdown execution-history surface
  - Why it matters: execution records now live in git history, the retired markdown surface no longer exists, and provenance stays recoverable without a parallel file layer
  - Related ids: `DEC-20260410-001`, `LOG-20260410-230133-logmig`
- Date: 2026-08-24
  - Change: document handling gained explicit per-window ownership, coordinated external opens and recovery, transferable tabs, document-scoped undo history, active-document-only file watching, and batched multi-file opening; edit-mode syntax highlighting became stable; editor and preview surfaces now remain warm across mode changes; compact tabs now remain warm across sidebar transitions while the native document title and sidebar controls retain their platform behavior; table-of-contents animation now settles deterministically; CI began enforcing renderer, highlighting, undo, and watcher tests
  - Why it matters: new windows and detached tabs remain independent, external files join the active window without duplicate state, large file sets no longer exhaust the process file-descriptor limit, long documents switch modes without rebuilding both native surfaces, sidebar transitions no longer rebuild the compact tab graph, wide compact windows devote the available toolbar space to tabs, the native title continues exposing the draggable file proxy, repeating unchanged rendering and highlighting no longer consumes transition time, sidebar animation work settles cleanly, undo and redo survive editor recreation and document moves, editor colors no longer disappear during view updates, and regressions now fail the build
  - Related ids: none yet
- Date: 2026-08-25
  - Change: sidebar transitions preserve the native visibility transaction while staging toolbar ownership at the visible endpoint; ordinary compact-mode window resizing is excluded from transition masking and refreshes only the live compact toolbar width
  - Why it matters: sidebar expansion and collapse remain animated, compact tabs and the native title stay hidden only while AppKit rearranges them, and resizing the window no longer makes the toolbar disappear or invalidates the hidden 200-tab strip
  - Related ids: none yet

## Active Blockers And Risks

- Blocker or risk: first implementation spike is not selected yet
  - Effect: the project can continue refining architecture without turning accepted direction into code
  - Owner: operator plus orchestrator
  - Mitigation: finish the framing docs and route the remaining open questions into a small first spike
  - Related ids: `IBX-20260409-001`, `IBX-20260409-002`, `IBX-20260409-003`, `IBX-20260409-004`

## Immediate Next Steps

- Next: accumulate and verify changes for the next release
  - Owner: orchestrator plus the release workflow
  - Trigger: accepted product work changes the published `1.2.0` baseline
  - Related ids: `STATUS.md`
- Next: finish `RSH-20260402-010` through `RSH-20260402-013`
  - Owner: orchestrator with operator review
  - Trigger: the `1.0.0` release is published
  - Related ids: `RSH-20260402-010`, `RSH-20260402-011`, `RSH-20260402-012`, `RSH-20260402-013`
- Next: choose and execute the first implementation spike
  - Owner: operator plus implementation agent
  - Trigger: framing docs and open intake are synthesized into a bounded task
  - Related ids: `PLANS.md`, `IBX-20260409-001`, `IBX-20260409-002`, `IBX-20260409-003`
