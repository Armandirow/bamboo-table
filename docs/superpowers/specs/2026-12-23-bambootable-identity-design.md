# BambooTable identity

## Intent

The app works but looks like stock macOS controls with a 🎋 emoji. It needs its own identity. This is a change of look, not of layout.

## Goals

- Recognisably BambooTable: its own icon, bamboo in the window, a modern developer-tool look.
- The active group stays obvious at a glance. Its colour drives every accent.
- Light and dark, following the system.

## Non-goals

- No layout or behaviour changes. The sidebar, table list, grid, tabs and shortcuts stay where they are.
- No new features.

## Decided in mockups

**Icon** — `assets/icon.svg` (arrangement A, "Fan"): a tapered stalk, upright at the foot and curving to 45° at the tip, three leaves (left, up, right), and a stack of flat discs under the arch. Cream ink and shoot-green discs (`#B6F23C`) on near-black. `assets/icon-paper.svg` is the light variant.

**Window**

- Title bar: the icon's mark, then "bambootable" in lowercase heavy type, with "table" in the group colour. A tint of the group colour fades out from the left.
- No coloured border around the window.
- Sidebar: the grove painting (`assets/grove.svg`: three jointed stalks with long narrow leaves) at the bottom, faint, tinted by the group colour. It sits behind the content and never blocks clicks.
- Group names in spaced capitals. The selected tab has an outline in the group colour.
- Structure / Content / Query: a rounded segmented control with the selection filled in the group colour.
- Grid: small capital column headers with a node-like tick between columns. The selected row is tinted with the group colour; edited cells stay amber.
- Connection sheet, group settings, quick jump, review sheet and alerts use the same colours and controls. Inputs in sheets must stand out clearly: their own fill and a visible border (dark `#0C0D10` / `#4A515C`, light `#FFFFFF` / `#B9B4A4`).
- Connection sheet: the engine is chosen with four chips of equal size, each with a same-size badge. Only engines the app supports can be picked.

**Empty states**

- No connections yet: the bamboo shoot (`assets/sprout.svg`) in the group colour, "Plant your first connection", the engine names and a "New connection" button. No app icon.
- Not connected: the same shoot, faded, above the error and "Reconnect".

**Colours**

| | Dark | Light |
|---|---|---|
| Background | `#101114` | `#FBFAF6` |
| Sidebar | `#16181C` | `#F2F0E9` |
| Fields and controls | `#1C1F24` | `#EFEDE5` |
| Text | `#ECEEE9` | `#1B1C19` |
| Secondary text | `#83877F` | `#85847C` |

Shoot green `#B6F23C` joins the group colour choices and is the default for new groups. Existing groups keep their colour. Where a group colour would be hard to read on a background, the app darkens or lightens it just enough.

## Approaches

1. **A theme layer over the current SwiftUI and AppKit views** (chosen). One place for colours and shapes, views restyled to use it. Keeps behaviour and tests.
2. Redraw every control from scratch. Matches the mockups more exactly, but loses system behaviour such as focus, keyboard and accessibility, for little visible gain.
3. Recolour only. Cheap, but it would not give the identity asked for.

## Left to the builder (my calls)

- The app icon is the dark variant, fitted to the macOS icon grid with its usual margin.
- Exact spacing, corner radii and painting opacity, starting from the mockup values (about 15%).
- The per-group "warning banner" option stays as it is.
- The welcome screen names only the engines that work today.

## Checking it

Screenshots of the real app in light and dark, in a local and a production group, compared with the mockups. Text in group colours meets 4.5:1 contrast. Existing tests stay green.
