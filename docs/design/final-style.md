# Default style: locked values

Locked by the owner on 2026-12-25. Do not change any value here without asking
the owner. The direction is compact and modern like macOS, but never glassy: no
blur and no see-through panels.

To see it, open [final-style.html](final-style.html) in a browser.

## Sizes and motion

| Part | Value |
| --- | ---: |
| Button height | 24px |
| Text field and dropdown height | 28px |
| List and table row height | 28px |
| Text size | 13px |
| Space left and right inside a button | 9px |
| Space between controls | 8px |
| Space inside a card or panel | 12px |
| Corner of buttons and fields | 5px |
| Corner of checkboxes and tooltips | 4px |
| Corner of cards, menus and dialogs | 9px |
| Hover and press | 90ms |
| Menus and toggles | 140ms |
| Dialogs and progress | 220ms |

The easing for all of them is `cubic-bezier(0.2, 0.8, 0.2, 1)`. When the system asks for
reduced motion, all times are 0.

Menus, dropdowns, tooltips and dialogs open with a fade and a 4px move down in whole
pixels, and never grow. Toasts fade in and rise 10px. All of them close at once.

## Colours

Values with 8 digits end with the opacity.

| Colour | Light | Dark |
| --- | --- | --- |
| Window and side panel | `#f2f5f3` | `#101411` |
| Content area, cards, menus | `#ffffff` | `#191e1b` |
| Text | `#1a241f` | `#e8ecea` |
| Second text | `#5b6660` | `#9ea7a2` |
| Lines between things | `#e0e4e1` | `#2c322f` |
| Button | `#ffffff` | `#272e2a` |
| Button, hover | `#f1f4f2` | `#323934` |
| Button, pressed | `#e6ebe8` | `#212724` |
| Button and field border | `#ced4d0` | `#3e4641` |
| Text field | `#ffffff` | `#121614` |
| Checkbox border, toggle off | `#7f8983` | `#79837d` |
| Main green | `#00884b` | `#00884b` |
| Main green, hover | `#00763a` | `#1c985a` |
| Green text and focus ring | `#007338` | `#9cd3af` |
| Selected row | `#0089491c` | `#40b27238` |
| Done | `#0b7743` | `#72d699` |
| Warning | `#905c08` | `#f3bd5c` |
| Error text | `#be222a` | `#fda19e` |
| Delete button | `#c52b30` | `#c52b30` |
| Text on the main green and on the delete button | `#ffffff` | `#ffffff` |

## Primitives

Height includes the 1 px border. Side space does not.

| Primitive | Height | Side space | Corner | Note |
| --- | ---: | ---: | ---: | --- |
| Button | 24 | 9 | 5 | Weight 500, 5 between icon and text, small shadow |
| Icon button | 24 x 24 | 0 | 5 | Icon is 15 x 15 |
| Dropdown button | 28 | 12 left, 8 right | 5 | Its text lines up with the text in the open list |
| Text field, search, number box | 28 | 8 | 5 | Weight 400. Same space above and below the selected text |
| Text area | free | 8 | 5 | 5 above and below, 20 line height |
| Stepper (- and +) | 28 | 2 | 5 | The two buttons inside are 22 x 22 |
| Tab group | 24 | 1 | 5 | 1 between tabs |
| Tab in a group | 22 | 9 | 4 | The selected tab has a small shadow |
| Underline tab | 30 | 10 | 0 | 2 px green line at the bottom |
| Checkbox | 16 x 16 | | 4 | |
| Radio | 16 x 16 | | round | |
| Toggle | 18 | | round | 32 wide, knob is 12 |
| Slider | 16 | | | Knob is 14 |
| Progress bar | 6 | | round | |
| Side list and menu item | 26 | 8 | 3 | Weight 500, 8 between icon and text |
| Menu | | 4 | 8 | Large shadow |
| Card | | 12 | 9 | |
| Tooltip | 28 | 9 | 4 | |
| Badge | 20 | 8 | round | 12 px text, weight 600 |
| Small text under a label | 18 | | | 12 px text, second text colour |
| Scrollbar | 10 | | round | |

## Rules

- **Text position:** centre by capital height and keep at least 4 px below the tails
  of p, g and y in tabs and buttons. The full rules are in the
  [UI plan](../ui-and-gui-plan.md#text-position-inside-controls).
- **Focus:** a 2 px ring in the green text colour, 2 px outside the control. Text
  fields instead get a main green border and a 1 px ring in the same green.
- **Pressed button:** pressed colour and 98% size.
- **Disabled button, field, checkbox, radio and toggle:** 45% opacity.
- **Whole pixels:** controls and lines never sit on half pixels.
- **Removable:** the whole style can be removed, or the style of one primitive.

If this file and the page ever differ, the page is right.
