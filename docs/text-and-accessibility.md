# Text and accessibility roadmap

Today the editor steps through UTF-8 by rune. The text renderer uses glyph advances, hosts send committed codepoints, and applications can visit the semantic tree. The following milestones require separate implementation and platform tests.

## Editing boundaries

Keep public offsets in UTF-8 bytes. Pin a Unicode version and its grapheme break tests. Share cluster boundaries across caret movement, pointer placement, Shift-selection, replacement, Backspace and Delete. Test combining marks, emoji modifiers, flags and joined emoji. Preserve invalid-input rejection and single-line restrictions.

## Shaping and bidirectional text

Define a renderer-independent run with font identity, direction, positioned glyphs and source byte clusters. Use it for measuring, wrapping, painting, hit testing, selection and caret placement. Test joining scripts and mixed directions with deterministic fonts. Define fallback order, missing glyph display, atlas limits and cache exhaustion. Browser hosts must supply fonts explicitly. Native discovery needs a deterministic override.

## Composition

Start with SDL. Copy preedit text and its selection ranges before the native event expires. Show preedit separately, send scaled caret geometry to the host and commit once. Suppress ordinary shortcuts during composition. Cancel on focus loss, removal, invalidation or shutdown. Verify candidate placement and cancellation with a real IME as well as synthetic tests.

## Accessibility

Extend the existing semantic visitor with roles, values and actions for checkboxes, ranges, trees, grids and tabs. Give one native adapter an owned snapshot with stable IDs across replay and virtualization. Keep masked contents private. Send actions back to the UI thread and reject stale, disabled or removed targets. Use platform tooling to verify discovery, focus, activation and state announcements before claiming screen-reader support.
