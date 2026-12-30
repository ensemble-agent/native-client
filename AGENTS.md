# Ensemble Native Client — Agent Guidelines

## Unified Design System & Web Parity

Every view, panel, viewer, modal, menu, banner, and overlay in Ensemble Native Client — explicitly including **Browser**, **Artifacts**, **Image Viewer**, **Workspace**, **Settings**, **Share**, **Model Picker**, **Composer**, and dialogs — **must** strictly follow Ensemble's unified design system, flow, theme tokens, and rounded-square button geometry, matching the web client (`ensemble-agent/ensemble`).

### 1. Theme Tokens (`lib/theme/ensemble_theme.dart`)
- Always use `context.tokens` (`EnsembleTokens`) instead of hardcoded colors for chrome, surfaces, borders, and text:
  - `t.bg` — primary content background
  - `t.sidebar` — panel/drawer/header chrome background
  - `t.surface` / `t.surfaceHover` — secondary controls, badges, subtle fills, active soft segmented pills, hover states
  - `t.popover` — elevated menus and popovers
  - `t.border` — 1px hairline dividers and control borders
  - `t.text` / `t.textSecondary` / `t.textMuted` — typography hierarchy
  - `t.codeBg` / `t.codeHeader` — code and media canvas backgrounds
- Reserve semantic accent colors (`EnsembleTokens.mint`, rose `#F43F5E`/`#E11D48`/`#FB7185`, sky `#38BDF8`, amber `#F59E0B`) for status indicators and destructive/active states only.
- Use `Inter` for UI copy and `JetBrainsMono` for paths, code, URLs, versions, counters, and readouts.

### 2. Rounded-Square Button Geometry
- **All clickable buttons** (including `IconButton`, `FilledButton`, `OutlinedButton`, `ElevatedButton`, `TextButton`, `InkWell`/`GestureDetector`/`Material` buttons, composer send/stop/mic/call/attach/more/context buttons, header/toolbar buttons, lightbox actions, modal/dialog actions, and scroll-to-bottom button) must use **rounded-square geometry**:
  - Standard / toolbar / icon / action buttons: `BorderRadius.circular(8)` (matching web `rounded-lg`).
  - Compact inner sub-controls (e.g., active segment inside a switcher, tight inline remove chips): `BorderRadius.circular(6)`.
- Never use `CircleBorder`, `StadiumBorder`, `BoxShape.circle`, `BorderRadius.zero`, or `BorderRadius.circular(999)` for clickable button hit areas or visual containers.
- Non-button circular elements remain circular: status dots, user avatars, progress spinners, resize handles, drag handles, toggle switch tracks/thumbs (`SpringSwitch`), and voice level orbs/indicators.
- Do not modify the icons inside buttons when adjusting button container shape.

### 3. Uniform Heights, Alignment & Toolbar Controls
- Keep sibling controls in the same header or toolbar at the **same height** (`32px` / `32×32` for standard panel headers and toolbars including Browser, Artifacts, Image Viewer, and modals).
- Action button groups in viewers and toolbars should use consistent presentation — do **not** alternate icon-only buttons and icon+text buttons randomly in the same control cluster. Prefer uniform icon-only square buttons (e.g., `32×32`) with clear tooltips and accessible labels.
- Segmented switchers (such as Artifacts Preview/Code) must use a rounded-square outer track (`BorderRadius.circular(8)`, `height: 32`, `padding: 2`, `t.bg` with `t.border`) and a soft theme-native sliding inner indicator (`BorderRadius.circular(6)`, `t.surface` with `t.border` and subtle shadow — avoiding harsh inverted fills and matching web's `--cgpt-surface` in both light and dark themes) with icons and labels dead-center vertically and horizontally (`height: 1.0` on label text styles).
- Panel headers on mobile must respect top safe-area insets by extending the `t.sidebar` background cleanly behind the status bar/notch.

### 4. Shared Behavior with Web
- Keep model provider grouping aligned with web's `shared/model-providers.ts` (for example, both `llama` and `muse` collapse into the single `Meta` group with `key: 'meta'`, `label: 'Meta'`, `iconKey: ModelIconKey.llama`, `order: 70`).
- Modals and full-screen overlays (such as `ImageLightbox`) must support edge-to-edge presentation (`useSafeArea: false`, `insetPadding: EdgeInsets.zero`), keeping `SafeArea` only on toolbars/chrome so media fills the viewport.
- Mobile top-anchored sheets (such as the Model Picker) must support both tap-to-dismiss and swipe-up-to-dismiss from the sheet **and** the dimmed backdrop area underneath it.
