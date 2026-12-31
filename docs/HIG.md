# Apple Human Interface Guidelines — verification checklist

This is a design/engineering checklist, not Apple approval or a certification of compliance.
See the linked [HIG](https://developer.apple.com/design/human-interface-guidelines/).

| Requirement | Implementation / evidence to inspect |
| --- | --- |
| [Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars) | Stable destinations with label + SF Symbol; actions live inside destinations; independent navigation stacks. |
| [Navigation](https://developer.apple.com/design/human-interface-guidelines/navigation) | System NavigationStack, back affordance and clear screen titles. |
| [Sheets](https://developer.apple.com/design/human-interface-guidelines/sheets) | Now Playing, queue, editing, import, and settings use standard components and dismissal actions. |
| [Lists](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables) | Native List, sections, contextual actions; explicit empty states; delete and reorder avoid destructive surprises. |
| [Playing audio](https://developer.apple.com/design/human-interface-guidelines/playing-audio) | User-initiated playback; pause, seek, skip, repeat, shuffle; media session and interruption handling. |
| [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) | System fonts, scalable layout, semantic colors, labels and values, non-color status, 44-point primary targets. |
| [Dark Mode](https://developer.apple.com/design/human-interface-guidelines/dark-mode) | System semantic background/foreground with appropriate contrast, accent not required to convey state. |
| [Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy) | Native Files picker only on explicit action; no sign-in, tracking, server, background network. |
| [Layout](https://developer.apple.com/design/human-interface-guidelines/layout) | Safe-area mini-player and navigation, full player adapts to larger text, landscape scrolling. |
| [Motion](https://developer.apple.com/design/human-interface-guidelines/motion) | Native transitions, no gratuitous animations; reduce-motion setting respected. |

## Verification gate

- [ ] All exact commit Swift unit tests pass; no compilation-only sign-off.
- [ ] Real iOS Simulator app builds and tests pass; capture actual app screenshots.
- [ ] Inspect light/dark, compact iPhone, large Dynamic Type, and accessible navigation.
- [ ] Generic iOS Release target builds with no signing credentials.
- [ ] Manual **physical iPhone** verification (not guaranteed by simulator): Files/iCloud,
  VoiceOver focus/rotor, adjustable seek, touch targets, Lock Screen controls, Bluetooth
  headphones, interruption/manual pause, background/foreground transitions.
- [ ] Review on iPad if claiming iPad compatibility; test multitasking size changes.

Record exact commit, test run, failed or skipped cases, and screenshots in verification notes.
