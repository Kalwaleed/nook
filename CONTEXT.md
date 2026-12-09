# Nook

A macOS utility that lets users assign custom names to virtual desktops (Spaces) and displays those names in Mission Control and in a persistent on-screen widget.

## Language

**Space**:
A macOS virtual desktop, identified internally by a stable UUID.
_Avoid_: Desktop (ambiguous with the Finder home screen), Workspace, Window

**Name**:
A user-assigned string that identifies a Space by purpose rather than position.
_Avoid_: Label, alias, title, tag

**Nook Bar**:
The persistent on-screen display showing the active Space's name. Appears in the notch on notch-equipped displays and as a floating pill on all others.
_Avoid_: Widget (WidgetKit connotation), indicator, badge

**Label**:
The name displayed over a Space's thumbnail when Mission Control is open. Named Spaces show their Name; unnamed Spaces show the macOS default ("Desktop N").
_Avoid_: Overlay (implementation term), badge, tag

**Active Space**:
The Space currently displayed on a given screen.
_Avoid_: Current space, focused space, selected space

**Active Space heading**:
The name of a screen's Active Space, shown as crisp text in a compact, translucent frosted-glass panel with a little padding around the name. The heading stays centered on that screen from the moment Mission Control opens until it closes and updates in place as the user swipes between Spaces.

**Collision**:
The state where two or more Spaces share the same Name.
_Avoid_: Conflict, duplicate

**Indexed Name**:
The Name followed by a sequential number during a Collision (for example, "Coding 1" and "Coding 2").
_Avoid_: Qualified name, disambiguated name, labeled name

## Relationships

- A **Space** has zero or one **Name**
- Clicking the **Active Space heading** opens its **Name** for editing.
- For an unnamed **Space**, the **Active Space heading** shows the same "Desktop N" as its Mission Control thumbnail. Clicking it lets the user enter a **Name**.
- After a swipe ends, the **Active Space heading** remains available to click until Mission Control closes.
- A **Collision** occurs when two or more **Spaces** share the same **Name**
- During a **Collision**, the **Nook Bar** and **Active Space heading** show the **Indexed Name**. Clicking the heading opens the saved **Name** for editing, without the display number.

## Example dialogue

> **Dev:** "When does the Nook Bar show an Indexed Name?"
> **Domain expert:** "Only during a Collision — if two Spaces are both named 'Coding', they become 'Coding 1' and 'Coding 2'. A Space with a unique Name always shows just the Name."

> **Dev:** "I click Email, type Inbox, then swipe away or close Mission Control. What name will I see when I come back?"
> **Domain expert:** "Email. Return saves the edit. Escape, swiping away, or closing Mission Control discards the unfinished edit."

## Flagged ambiguities

- "Coding 1/4" format (ratio) was initially proposed but superseded: the correct Indexed Name format is "Coding 1", "Coding 2" — sequential index only, no total count.
