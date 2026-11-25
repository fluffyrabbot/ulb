# Universal Like Button

A floating reaction button and personal reaction archive for macOS. Drag an image, a
file, a link or text onto the button and drop on a reaction, or keep reacting as you
already do on X, Bluesky, Reddit, YouTube, GitHub and Pinterest — everything is saved as
ordinary files in Finder (`~/Universal Like Button`, or any folder you choose), with no
account and no lock-in.

The button and the history window are for the Mac. The history itself, and the program a
browser saves through, also build and run on Linux and Windows, where the browser
extension saves into the same folders and the file manager is the history; see
[On Linux and Windows](#on-linux-and-windows). See [RELEASE.md](RELEASE.md) for release
packaging, Chrome Web Store submission, and launch gates.

## Engineering highlights

A few systems and macOS implementation details covered in [Decisions](#decisions):

- **Folders as the database, zero index drift:** `Sources/LikeButtonCore` treats Finder folders and ordinary files as the sole source of truth, using OS-level locks (`flock` / `LockFileEx`), atomic non-overwriting renames, and entry-by-entry directory enumeration to avoid cross-platform races observed on Windows.
- **OS-native provenance across three kernels:** Provenance and source URLs are written to macOS extended attributes + Finder *"Where from"*, Linux `user.*` / `xdg.origin.url` xattrs, and Windows NTFS alternate data streams + `Zone.Identifier`, with NFC-normalized Windows-safe portable filenames.
- **Platform-independent vector icon outlines:** `TrueTypeOutlines.swift` parses the bundled Tabler `.ttf` tables directly without CoreGraphics so macOS, Linux, and Windows emit identical SVG outlines to the browser extension and landing page.
- **Zero-dependency local MCP server & cross-language parity:** `ModelContextServer.swift` speaks stdio JSON-RPC 2.0 (`serve-mcp`) directly over the live folder store, while shared fixtures in `TestSupport/` and `PageTests/` hold Swift and JavaScript to the exact same store, site-permission, and reaction-set rules.
- **Native AppKit/SwiftUI polish:** Perceptual ink-density backing for transparent diagrams (`ThumbnailBacking.swift`), block-aware browser text-fragment deep links (`PassageAddress.swift`), and full keyboard/Undo-from-Trash triage (`HistoryReview.swift`) in a menu-bar app with no main menu.

## Use

- Drag content over the button; it expands into one cell per reaction, and the name of
  the reaction the drag is over is shown above its cell. Drop on a cell, and a check
  mark on it says the content was saved: it comes once the content is in its folder.
  A save that fails says so, and why.
  A pointer carrying nothing opens it too, once it has rested there a moment.
- Click a reaction on the button to open the history at that reaction; the menu bar
  item's Show History opens it as it was left. Control-Option-Command-L saves the clipboard
  under the first reaction, and the menu bar item's Save Clipboard As saves it under
  any. To make a click on a reaction save the clipboard under it instead, set
  Clicking the Button to Saves the Clipboard in the settings.
- Note Where Copies Come From, in the General pane of the settings and in the
  extension's toolbar popup, and off until turned on, has a clipboard saved afterwards say which application it was copied
  in, and, with the browser extension, which page: the item then opens its page, and
  copied text the passage itself. What you copy is not read or kept until you save it.
- Drag the button itself to move it; it starts there the next time. Where a screen has
  no room to the right of it, the button opens to the left instead, with its first
  reaction still where the button is. To have it open in a column, set The Button
  Opens to In a Column in the settings; a column opens downward, or upward where the
  screen has no room below it. The menu bar item opens the history.
- At the first launch the application registers itself with the browsers in use and
  opens Getting Started. Its first step, Choose a starting setup, shows six setups
  side by side, each with its reactions and a line of what it sets: Passive Feed
  Archive, Visual Reference Library, Research & Reading Queue, Developer & AI Memory,
  Expressive Scrapbook and Strict Manual Vault. A click on one applies it. It gives the
  button the setup's reactions as Use These Reactions would, so a reaction that holds
  items, or that you made or renamed, stays; and it sets how reactions are drawn, what
  a click on the button does, whether the button is shown and opens in a row or a
  column, which reactions given on sites are recorded, whether the origin of copies is
  noted, and the history's layout, grouping and item size. It also turns the count of
  posts seen off. Nothing keeps the setup: each of these can be changed afterwards in
  the settings. The setup applied is marked, and a line under the six says what came
  of it; a setup whose reactions cannot be made changes nothing, and the line says why.
  Beside the button's preview, Customize Reactions… opens the choosing of the button's
  reactions.
- The steps after the first follow the setup applied last. Before any is applied, and
  for Expressive Scrapbook, they are what the button does, the connection to the
  browser, the switch over what is recorded on sites, and where the items are kept.
  Passive Feed Archive has the connection with that switch in it, then the import of
  an archive (Open Archive Import… opens the Archive pane), then where the items are
  kept. Visual Reference Library and Research & Reading Queue start with what their
  button does, dropping images on a column or a click saving the clipboard, then the
  connection and where the items are kept. Developer & AI Memory starts with the
  command that serves the history to an assistant (see
  [For assistants and other programs](#for-assistants-and-other-programs)), with Copy
  Command, then the connection and where the items are kept. Strict Manual Vault has
  only what the button does and where the items are kept, and says that site recording
  is off and the extension is optional. Done, with the switch left on, answers the
  notice the Browser pane would show. Getting Started… in the menu bar item, or Choose
  Setup… in the General pane, opens it again.
- A setup can be offered by a link: `universal-like-button://profile/` and the setup's
  identifier, such as `universal-like-button://profile/passive-archive`, opens Getting
  Started with the setup in a banner above the steps, which says what applying it
  would add, remove and set. Apply gives it, and Dismiss leaves everything as it is;
  nothing changes before either. A setup that cannot be applied stays offered. The web
  page shows the six too, and its address with `#profile=` and an identifier after it
  selects one there; the page's Open in the application is such a link.
- Customize Reactions… in Getting Started, and Choose Reactions… at the foot of the
  Reactions pane, open the choosing of the button's reactions, in a window of its own
  in front. Where the store is as it was made, with the standard five reactions and
  nothing in them, it starts with nothing chosen: take a set made beforehand (Standard, Like
  and Love, Five Grades, For and Against, Feelings, Kept for Later, Verdicts, Topics,
  Animals or Astrology) and change it afterwards, or Choose My Own and click each of
  up to nine reactions. Like and Love are marked out to begin with, and neither has to
  be taken. The common reactions are shown under what they mean, and the search field
  finds the rest; Return there chooses the first found. A click on a chosen reaction,
  below or on the button drawn above, takes it back. Use These Reactions gives the
  button what is chosen, in the order chosen, and the line beside it says beforehand
  what that adds and removes. Not Now leaves the button as it is. Opened later, it
  starts from what the button has; a reaction that holds items, or that you made or
  renamed, stays whatever is chosen, and is drawn fainter on the button above.
- Once the button has its reactions the window shows its card: a name for the kind of
  button it is (The Connoisseur, The Critic, The Zookeeper and others), its reactions,
  and a sentence or two of what it holds. Copy Picture puts the card on the clipboard
  as a picture, 1200 by 630, to paste wherever you like. The card tells the registry's
  reactions you chose and only how many you made or renamed yourself, never their
  names or pictures, and nothing is sent anywhere. Copy Link will copy an address
  that draws the same button on the web page; it waits until the page is published.
  Change… goes back to the choosing, and Show Card there returns to the card while
  the button is as chosen.
- A button someone shared can be taken as a start. On the web page that draws it,
  Open in the application hands it to the application, which opens the choosing with
  its reactions chosen. Or copy the link, or the code alone, and take A Shared Button
  among the sets made beforehand. Either way the window says what kind of button it
  is and what of it is not here: the reactions its owner made by hand, which a link
  does not tell, and any your button has no room for. Nothing changes until Use These
  Reactions, and what you keep stays as with any other choice.
- The Connect your browser step of Getting Started, and the Browser pane,
  say whether the extension is connected: the host notes each time a browser reaches
  it, and the extension asks once a minute while the browser runs, so a browser heard
  from in the past two and a half minutes is connected. Until the extension is
  connected they say how to get it: from the Chrome Web Store once
  `BrowserIntegration.storeExtensionIdentifier` names its listing, else loaded
  unpacked from the source.
- Settings… in the menu bar item, or Command-Comma in any of the application's
  windows, opens the settings: a General pane for what a click on the button does,
  how reactions are drawn, whether Universal Like Button starts at login (`SMAppService`),
  automatic app updates, and Choose Setup…, which opens Getting Started (and, in a build
  that holds a license, the license's status), a Reactions pane, a Browser pane that
  registers the application with the browsers and says what is recorded of what is
  done in them, a Rates pane for how often you react to what you see, and an Archive
  pane that imports bookmarks and reactions given on sites from files kept elsewhere.
  The menu bar item keeps what is done often: Show
  History, Save Clipboard As, Hide Button or Show Button, Settings…, Getting Started…,
  Check for Updates…
  (powered by Sparkle 2 when configured with an HTTPS appcast feed and EdDSA public key),
  and About Universal Like Button (which shows the version and the icons' attribution). Command-W closes a
  window, and in a text being edited, such as a reaction's name or the history's
  search, Command-X, C, V, A, Z and Shift-Command-Z cut, copy, paste, select all, take
  back and make again.
- The Reactions pane, which the button beside Reactions in the history's sidebar
  opens too, is where reactions are made: add up to nine reactions, rename them,
  drag them by their handles into order (the first is where the clipboard shortcut
  saves), and click a reaction's symbol to choose its emoji, its icon and colour, or a
  picture (an image can also be dropped on the symbol). Deleting a reaction that holds
  items offers to move them to another reaction first; either way its folder goes to
  the Trash. Choose Reactions… there opens the choosing from those the application
  offers, for several at once or a set made beforehand.
- Show Reactions As, in the General pane, switches every reaction between its emoji
  and its icon from the Tabler set, or for an animal its picture from Fluent UI Emoji, on the button, in the menus, in the history and in
  the browser. A reaction with a picture shows it either way; one without an emoji
  shows its icon either way.
- The history has a sidebar of every reaction and of every kind there is anything of
  (images, videos, links, text, other files), each with how many items it holds, and
  lists items under the day they were saved. A reaction, kind or site with nothing in
  it says so by its name, and an empty reaction offers its folder. Images, videos and documents show Quick Look thumbnails, and a link the
  mark of the site it leads to, as Sources marks it; a picture
  that is lines on nothing, as a diagram or a logo often is, is given paper behind it
  in the dark appearance if the lines are dark, and slate in the light if they are
  light. The
  window's title is the part of the history shown, with how many items under it, and
  its toolbar holds the layouts, the review and the search field. The search field
  (Command-F) finds the items that hold every word typed, each in their name, title,
  page, web addresses, application or text, and Return there goes back to the items. Click to select,
  Command-click to add or remove, Shift-click for a run; the arrow keys move the
  selection (with Shift, they extend it), Command-A selects everything, Space opens
  Quick Look, which follows the arrow keys, Return or a double click opens, and
  Command-Delete moves the selection to the Trash. Drag an item out of the window to
  give it to another application.
- The View menu in the history's toolbar gathers the items shown by the session,
  day, week or month they were saved in, or by the site or the application they came
  from. A session is one sitting: it lasts until more than half an hour passes without
  a save, and is headed by its day and its first and last times; an item imported from
  an archive is a session of its own. Sites and
  applications are in the order of their newest item, and the arrow keys and a review
  follow the order shown. Sessions, sites and applications each say how many items
  they hold. The choice is kept for the next launch.
- Under Sources the sidebar lists the sites items were saved from, each with how many,
  the site with the most first, and each marked with its first letter on a colour of
  its own. A click on one shows what came from it, to search,
  group, sort or review as any other part of the history. Eight are listed until Show
  All is clicked.
- The same menu shows the history as a list instead of a grid: one item to a line,
  with its name, reaction, kind, site, application, the date it was saved (Today,
  Yesterday and the days of the past week by name) and its size. A click on a column's heading sorts the list by it, and a second click sorts
  it the other way. A narrower window leaves out columns, the application first and
  the name never. Selecting, the keys, the menu, dragging and a review work on rows as
  on the grid's cells, and the layout and the order are kept for the next launch.
- The slider under the grid sets how large its items are drawn; Command-Plus and
  Command-Minus, Larger and Smaller in the View menu, or a pinch on the trackpad do the
  same. Items too small for a caption are drawn square, with the reaction of each
  marked in its corner where those shown are under more than one, and the line beside
  the slider says what the caption would of the one selected. Resting the pointer on
  an item says the same at any size. The size is kept for the next launch.
- To move items to another reaction from the history, drag them onto the reaction in
  the sidebar, choose it under Move To in their menu, or press the number of its place
  on the button, 1 to 9. A drag or a menu on a selected item moves the whole selection.
  A record of a reaction given on a site is copied there instead, and stays on record;
  its menu says Copy To.
- Command-Z in the history takes back the latest move or removal, and
  Shift-Command-Z makes it again. A removed item comes back from the Trash to where it
  was, selected.
- Review, in the history's toolbar or Command-R, goes through the items shown one at a
  time, each drawn as large as the window allows, starting at the selected item.
  Review from Here in an item's menu starts at that item, and Review in the menu of a
  reaction, a kind or a source in the sidebar goes through that section from its first
  item. A number moves the item to the reaction in that place and goes on to the next; the
  number of the reaction it is under keeps it there and goes on. Right Arrow keeps it
  and goes on, Left Arrow goes back, Delete moves it to the Trash, Return opens it,
  Space opens Quick Look, and Command-Z takes back the latest move or removal. Escape
  or Done ends the review with its item selected. The buttons under the item do the
  same, and a line under them names each key, with what Command-Z would take back
  while there is something to. When nothing is left, Done and Undo are offered there.
- Everything saved is an ordinary file in `~/Universal Like Button`, in a folder named for its
  reaction: `❤️ Love/2026-11-19 14.02 NASA on X.jpeg`. Links are `.webloc` files and text
  is `.txt` files; a `.url` file, as Windows and Linux keep a link, is read as a link
  too. The folder can be used directly in the Finder, and the history
  follows within a moment: put a file into a reaction's folder to save it under that
  reaction, move it to another reaction's folder to change its reaction, rename it, or
  move it to the Trash. Move to Trash in the history does the same. A new folder is a
  new reaction, and renaming a folder renames its reaction: a leading emoji and a
  space make the emoji, and the rest is the name. The Finder's Get
  Info shows where a saved item came from under "Where from".
- Kept In, in the General pane of the settings, says which folder that is: Show in
  Finder opens it, and Change… chooses another, on any disk. Into an empty folder the
  items can be moved, all of them or none, or a new store started there with the items
  left where they were, and while they are moved nothing is saved, by the button or
  from the browser, each of which says so; a folder that already holds reactions and
  items is used as it is; a folder that holds other files is offered a `Universal Like Button` folder of its
  own inside it, since every file and folder in it would be read as an item or a
  reaction. The application then opens again with the new folder, and the browser saves
  into it from the next request. A folder moved or renamed in the Finder is found
  again when the application next opens. A chosen folder that is not there, as on a
  disk not connected, is not made again: the application asks to try again or choose
  another, and the browser is told its items cannot be saved until then.
- The home folder is not one macOS guards, so neither the application nor the browser
  is asked for access to the store there. A store chosen in the Downloads folder is
  used under the access macOS gave the application once, and the browser's helper
  saves under the browser's own access to it; a store an earlier version made in
  `~/Downloads/ulb` is no longer looked for, and is chosen as any other folder is. A
  folder chosen in the Desktop, Documents or iCloud Drive is guarded: macOS asks
  the application once, and may ask the browser once when it first saves there. Builds
  signed with the same certificate keep that access; a build signed with another asks again.
- In a Chromium browser with the extension loaded: right-click and open Save with
  reaction. A greyed heading names what will be saved (Save image, Save video, Save
  selected text or Save page) and the reactions follow it. On a link, Save link and Save image behind
  link are nested menus at the bottom, each holding the reactions. Or click the toolbar
  button to react to the current page. The extension suggests Option-Shift-L for the
  toolbar button; the browser assigns it only if nothing else holds that shortcut.
  At the foot of the toolbar popup, Diagnostics, closed until opened, holds Copy page
  diagnostic. It puts on the clipboard, as JSON, the extension's version, the host of
  the current tab, which of the extension's shared scripts are loaded in that page,
  and how many there are of the elements the site scripts look for (`article`
  elements, as X draws posts; Reddit's posts in both layouts; Bluesky's posts;
  YouTube's like controls; GitHub's star controls; Pinterest's pins). Nothing else of
  the page is in it, neither its text nor its full address. On a page the extension
  cannot read, the counts are zero.
- When the extension is added, it opens a page that asks, once, to show the reactions
  beside the pointer on every site. Given that, a right-click on an image, a video, a
  link or selected text on any site shows a bar of the reactions just left of the
  pointer, beside the browser's menu, and one click on a reaction saves what was
  clicked, as the menu would. Declined, the menu is unchanged. The switch On every
  site in the toolbar popup turns the bar off and on again, asking the browser for
  its leave if it was declined. The bar is a row unless The Reaction Bar Opens, in
  the application's settings or under Lay Them Out in the popup, is set to a column;
  a column runs down from the pointer's level, and in a short window on into another.
- On X (x.com, twitter.com), the browser's own menu offers no image or video to save:
  X covers each image with a link and plays each video from an address only its page
  can read. A right-click on an image or video there also shows a bar of the reactions
  just left of the pointer, beside the browser's menu; one click on a reaction saves
  the image at the size it was posted, or the video as its best MP4 file. The bar
  neither cancels nor stops the right-click, so X and the browser behave as before.
  To find a video's file, the extension asks X's embedding service
  (`cdn.syndication.twimg.com`, what embedded posts are drawn from) for the post; that
  service is undocumented, and it gives nothing for protected or age-restricted posts.
  The best file is the one of highest bitrate whose size, judged from its bitrate and
  the video's length, is within the 250 MB the application takes for a video, so a long
  talk is saved at a lower quality rather than not at all.
- The application keeps a record of the reactions you give on six sites with each
  site's own controls, each gesture apart from every other:

  | Site | What is recorded | Filed under |
  |---|---|---|
  | X | a like (the heart, or the L key), a bookmark (its control, or the B key) | `🤍 Liked on X`, `📑 Bookmarked on X` |
  | YouTube | a like of a video | `▶️ Liked on YouTube` |
  | Reddit | an upvote of a post; a save of a post, on old.reddit.com only | `⬆️ Upvoted on Reddit`, `📥 Saved on Reddit` |
  | GitHub | a star on a repository | `🌟 Starred on GitHub` |
  | Bluesky | a like of a post, a post added to saved posts | `🩵 Liked on Bluesky`, `🦋 Saved on Bluesky` |
  | Pinterest | a pin saved with the Save control | `📍 Saved on Pinterest` |

  Each is filed as a copy of what was reacted to, named for it and dated to the
  moment, so that it outlasts the site's page: a post on X, Reddit or Bluesky as each
  of its pictures and videos (up to four), or, where it has none that can be fetched,
  as its words in a text file; a pin as its picture. A video on YouTube and a
  repository on GitHub are filed as links, as is anything whose copy cannot be had,
  with the page the reaction was given on. Taking a reaction back moves its record,
  every copy of it, to the Trash. The history shows each among All Items, and each record alone under Given
  Elsewhere in its sidebar; these reactions are not on the button or in a menu. To
  file a copy of one of their items under a reaction of the button, drag it onto that
  reaction, choose it under Copy To in its menu, or press its number in a review. To show several of these records as one, drag
  one's row onto another's under Given Elsewhere, or choose Group With in its menu:
  the likes on X and those on Bluesky become one row, Likes, that shows both and
  opens to each. A group's menu has Ungroup, and a row's has Remove from Group; the
  folders and the items in them stay as they were. Only what is given in a browser with the
  extension is seen, not what is given on a phone or in a site's own application, and
  nothing is recorded in a private window. What each site's script was written from,
  and what it does not notice, is under Decisions.
- This record is on unless you turn it off, and one switch turns all of it off:
  Record Reactions Given on Sites, in the menu bar's menu, at the head of the Browser
  pane of the application's settings, and in the toolbar button's popup, which sets
  the application's. The Browser pane says so once, with the way out beside it. Under
  the one switch each site has a row, with a switch for each gesture given on it;
  turning the one off leaves those as they are.
- The Archive pane of the settings imports what was kept elsewhere: a browser's
  bookmarks exported as HTML, the `like.js` file of X's archive of your data, GitHub's
  list of your stars as JSON, or Bluesky's list of your likes as JSON. Choose File…
  takes the file, and the format is set from its name or contents where they tell it;
  the pane then says, before anything is saved, how many entries would be imported and
  how many are already saved. Import saves them. A reaction given on a site goes into
  that site's folder (`🤍 Liked on X`, `🌟 Starred on GitHub`, `🩵 Liked on Bluesky`),
  recorded as the browser records one; a like keeps the post's words where the file
  holds them and is otherwise a link, and nothing is fetched. A bookmark goes into the
  button's first reaction, as a link. What is already saved is left out: a record of
  the same reaction given to the same thing, or an item with the same address once
  tracking parameters, a leading `www.`, a trailing slash and the fragment are set
  aside. Records that name no web page, such as a bookmarklet, are counted as left
  out, and an entry that could not be saved is reported with its reason. There is no
  cap on how many entries one import saves. X's archive does not say when a like was
  given, so each is dated as its post was, from the post's number. A bookmark, a star
  and a like on Bluesky are dated by the date the file gives them, and otherwise by
  the time of the import.
- The Rates pane of the settings says how often you react to what you see on X,
  Bluesky and Reddit: of the posts seen on each in a day, the last 7 or 30 days, or
  ever, how many were given each of its reactions, and the share that is, with a chart
  of each site's first reaction by day over the past 30 days. Nothing is counted until
  Count Posts Seen is turned on there or in the toolbar button's popup. A post is seen
  once at least half of it, or half the window's height of a tall one, has been on the
  screen for a second in a tab that is shown, and counts once a day however often it
  is seen; a reaction counts once a day too, and one taken back the same day stops
  counting. Only the numbers are kept, by day and site, in `reaction-rates.json` beside
  the settings (`~/Library/Application Support/com.memorysynchub.universal-like-button`
  on a Mac); which posts were seen stays in the browser's memory until the day ends or
  the browser closes. Reactions are counted whether or not they are recorded. Nothing
  is counted in a private window, and Remove All Counts starts again from nothing.

## Browser extension

The extension in `BrowserExtension/` targets Chromium browsers. It is tested in the
Chromium build Playwright ships; Google Chrome is expected to behave the same.
Registering, by the application on a Mac and by `like-button-host install` on Linux and
Windows, covers Google Chrome, Brave, Chromium and Microsoft Edge, and on a Mac Arc,
Vivaldi and Opera as well, each only where its profile directory shows it is in use.
Every one but Chromium is untested. Brave's directory is taken from its source code,
not its documentation: on a Mac and on Windows it reads Chrome's, so the host is written
into both Chrome's and Brave's own. Helium is not covered.
To connect it:

1. The application registers itself at its first launch; Register in the Browser pane
   of its settings does it again. This writes a native messaging host manifest, naming
   the application's executable, into each browser's support directory. If the
   application is moved later and the previous binary is gone, it updates existing
   registrations automatically on launch.
2. Open the browser's extensions page, turn on Developer mode, choose Load unpacked and
   select `BrowserExtension/`.

A browser reads an unpacked extension's files only when it loads or reloads it, so the
copy loaded this way looks at `manifest.json` on disk every half minute and reloads
itself when the version there is not the one it was loaded with. This has been
exercised in the Chromium build only. It needs Developer mode left on: with it off, the
browser disables an unpacked extension that reloads. A copy loaded before this was
added has no such check and needs Reload pressed once on the extensions page.

The extension's identifier is fixed by the public key in `manifest.json`. The private
half is not in the repository; it is at
`~/.config/universal-like-button/browser-extension-key.pem` on the machine that created it,
and is only needed to pack the extension for distribution outside a store. For Chrome Web
Store uploads, `npm run package-extension` (via
`Scripts/package-extension.mjs`) writes a zip with `"key"` stripped; once the store assigns
its extension ID, setting `BrowserIntegration.storeExtensionIdentifier` adds it to
`allowed_origins` alongside the unpacked development identifier.

### On Linux and Windows

On Linux the browser starts `like-button-host`. The Linux archive contains that
program, its icon resources and the unpacked extension. Start your native Chromium
browser once to create its profile, then extract the archive to a permanent directory
in your account and register the host. For the x86-64 build:

```sh
mkdir -p "$HOME/.local/lib"
tar -xzf universal-like-button-0.1.0-linux-x86_64.tar.gz -C "$HOME/.local/lib"
"$HOME/.local/lib/universal-like-button/like-button-host" install
```

In `chrome://extensions`, enable **Developer mode**, choose **Load unpacked**, and
select `~/.local/lib/universal-like-button/BrowserExtension`. Keep the extracted
directory in place. The browser starts the host on demand. No Swift installation
is needed to use the archive. To build one from source on Linux with Swift and GNU
binutils, run `sh Scripts/package-linux.sh`; the archive is written to `build/linux/`.

For a source build on Linux or Windows, the host needs a Swift toolchain to build.
On Linux, built this way, with Swift's runtime linked in, it needs none to run. On
Windows leave `--static-swift-stdlib` out: the toolchain there has no static form of
what its networking library depends on, so the program needs the Swift runtime the
toolchain installs. The build puts the core's resources, which hold the icons, beside
the program, and they must stay beside it.

```bash
swift build -c release --product like-button-host --static-swift-stdlib
```

```bash
swift build -c release --show-bin-path
```

The second command prints where the program was put, which differs by platform; the
commands below are run there.

```bash
./like-button-host install
```

That command registers the program with the Chromium browsers in use, as the
menu command does on a Mac; then load the extension as above. On Linux a browser reads
a file in its own configuration directory; on Windows it reads a key in the registry
of the person signed in, which names one file kept in the account's local application
data. Items go to `Universal Like Button` in the home folder, unless `storeDirectory`
in the program's `settings.json` names another folder, links as `.url` files, and
deleting in the file manager is the way to remove one. The settings file is in the
program's directory under the configuration folder (on Windows, the local application
data). Reactions are drawn as emoji, and as icons where a reaction has none, unless
`symbolStyle` in that file is `icons`: nothing on these platforms sets it yet. A
reaction's picture is sent as it is stored, not
scaled. The popup's Count Posts Seen switch works there too, and the counts are kept in
`reaction-rates.json` beside the settings; nothing shows them yet. A browser installed as a Flatpak or Snap package is not covered: it keeps its
files elsewhere and may start no program outside its package.

On Windows the store's own files (`.reaction.json`, `.reaction-order`,
`.reaction-groups`, `.reaction.png`, `.store.lock`, `.incoming`) are hidden from the history by their leading dot, as everywhere, but
Explorer shows them: it hides by an attribute, which the program does not set.

Both are verified on real machines, not only in a container: on CachyOS (x86-64,
Btrfs) and on Windows 11 (x86-64, NTFS), the Swift suites pass, and the extension's
tests pass with a real Chromium starting the program as built for release. Neither has
been used by hand in a desktop session yet.

## For assistants and other programs

An item's origin is in its file's extended attributes, which most programs never read
and which an upload, an archive or many synchronised folders leave behind. So the
history is also given as one plain record per item, for an assistant such as Claude
or ChatGPT, or any other program, by two commands. On a Mac they are the
application's own executable; elsewhere they are `like-button-host`. Either reads the
folder the items are kept in, as Kept In says on a Mac, or the one `--store <folder>`
names.

```bash
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" export > items.jsonl
```

`export` writes every item as JSON Lines, newest first: one line to each file in a
reaction's folder, so a record of a reaction given on a site and its copy under a
reaction of the button are a line each. A line holds the item's `id` (its reaction's
folder and its file name), its `file`, its `reaction` (`identifier`, `title`, `emoji`,
`isExternal`), its `kind` (`image`, `video`, `link`, `text` or `file`), its
`captureDate` in ISO 8601 and UTC, and as far as they are known how it was saved
(`method`, `externalReaction`), the application (`applicationName`,
`applicationIdentifier`), the `title`, the `sourceURL`, the `pageURL` and `pageTitle`,
the `site`, a link's `url`, a text's `text` and the `fileSize`. How many items were
written is said on standard error.

`serve-mcp` serves the history over the Model Context Protocol, on standard input and
output, to the assistant that starts it. With Claude Code:

```bash
claude mcp add universal-like-button -- "/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" serve-mcp
```

In Claude Desktop, or any other application that takes a list of servers, the server
is the same program with `serve-mcp` as its one argument. It has three tools, each of
which only reads:

- `reactions`, with no parameters, lists the reactions with their `identifier`,
  `title`, `emoji`, `isExternal` and `itemCount`, and the groups under Given Elsewhere
  with their `identifier`, `title` and `members`.
- `items` searches the items, newest first, by `words` (each of which the item's name,
  title, page, application, web addresses or text must hold), by a `reaction` or a
  `group` (not both), and by `kind`, `site`, `application`, `since` and `until` (a day
  as `YYYY-MM-DD`, or a moment in ISO 8601). It gives `limit` items, 25 unless told
  otherwise and at most 200, after passing over `offset` of them, with the `total` that
  match. A text is given up to 1,000 characters, with `isTextShortened` when it is cut
  short, and a search by words also says which fields matched (`matchedFields`) and,
  where it has one, gives an excerpt (`snippet`).
- `item` gives one item by its `id`, with a text whole and an image's picture where it
  is PNG, JPEG, GIF or WebP of at most 3 MB, unless `includeImage` is false; where the
  picture is left out, `imageOmittedReason` says why.

An answer is its JSON as structured content and the same JSON as text, for a client
that reads only the text; a picture follows as an image. A call that cannot be answered,
as while the store is being moved or its folder is not there, gives a text marked as an
error that says why. Each call reads the store as it is then. Every reaction is
offered, those given on sites among them, and nothing the server is asked saves, moves
or removes an item. The server tells the assistant that what items hold comes from the
web and from other people, to be read as data and not followed.

## Build, run, test

The Xcode project is generated from `project.yml` and is not committed.

```bash
xcodegen generate
```

```bash
xcodebuild -project UniversalLikeButton.xcodeproj -scheme UniversalLikeButton -derivedDataPath build -quiet \
  APPLE_SIGNING_IDENTITY="$(node Scripts/signing-identity.mjs)" build
```

The application is signed with the Hardened Runtime by `APPLE_SIGNING_IDENTITY`, or when it is
unset by the first `Apple Development` identity in the keychain; with neither the build fails,
as it is never signed ad hoc. `APPLE_TEAM_ID` sets the team when it is exported.

```bash
open "build/Build/Products/Debug/Universal Like Button.app"
```

```bash
node Scripts/package-macos.mjs
```

`Scripts/package-macos.mjs` builds the `.app`, verifies embedded Sparkle frameworks, signs it inside out with the Hardened Runtime, and writes `build/release/UniversalLikeButton-<version>.dmg`. With `--release` it signs with Developer ID, notarizes and staples the disk image, then writes the Ed25519-signed Sparkle 2 `appcast.xml` (see [RELEASE.md](RELEASE.md)); `Scripts/generate-appcast.mjs` writes an appcast on its own.

```bash
swift test
```

On Linux and Windows, or in a container from a Mac, the same command builds and tests
everything but the macOS application: the core, the browser's host and the host
program. The second form keeps the container's build apart from the Mac's.

```bash
docker run --rm -v "$PWD":/source -w /source -v ulb-linux-build:/build swift:6.4 swift test --scratch-path /build
```

One script per platform runs every suite that runs there: the Swift suites, the
host's release build, the extension's tests against that build, and the page's tests.
The Linux one needs only a container tool and Node, since Swift runs in the official
image; the Windows one needs the Swift toolchain and Node. Both need Chromium and
WebKit in Playwright's cache, and fail without them: run by hand, a test that needs
the host or a browser is passed over where either is missing, and the scripts set
`LIKE_BUTTON_EVERY_TEST_REQUIRED=1`, which makes that an error. A machine whose
distribution Playwright builds no WebKit for names the browsers it has in
`LIKE_BUTTON_PAGE_ENGINES`, as the fleet's Linux machine does with `Chromium`. Each
leaves the checkout as it found it.

```bash
sh Scripts/verify-linux.sh
```

```bash
powershell -ExecutionPolicy Bypass -File Scripts\verify-windows.ps1
```

`.local-ci.json` gives the same two commands to the fleet's Linux and Windows
machines, which check out a pushed commit and run them.

The extension's tests need the application built first, or on Linux and Windows the
host program; they drive a Chromium build from Playwright's cache with a throwaway
profile and a temporary store. `LIKE_BUTTON_HOST_EXECUTABLE` names a host built
elsewhere. On Windows the host is registered under a registry key of the person signed
in, so the test files run one at a time there (`node --test --test-concurrency=1`), and
the key is put back as it was.

Install the root Node workspace dependencies once (`BrowserExtensionTests` and `PageTests` share one Playwright install):

```bash
npm ci
```

```bash
npm --workspace=BrowserExtensionTests test
```

After a change to anything in `BrowserExtension/`, once it is complete and its tests
pass, give the files a new version. One test fails until this is done, and the loaded
copy reloads itself within half a minute of it.

```bash
npm --workspace=BrowserExtensionTests run record-extension-version
```

The web page in `docs/` is plain files with no build step. Its tests drive it in the
Chromium and WebKit builds from Playwright's cache, at 320 pixels and at a desktop
width. The same tests open the address the application makes of a copied passage, for
each passage of `PageTests/passages`, and see the browser go to it.

```bash
npm --workspace=PageTests test
```

To run every macOS verification check sequentially (`swift test`, `xcodebuild`,
`BrowserExtensionTests`, and `PageTests`) with every test required:

```bash
sh Scripts/verify-macos.sh
```

To look at the page, serve the directory and open `http://127.0.0.1:4173`:

```bash
python3 -m http.server 4173 --bind 127.0.0.1 --directory docs
```

After a change to `ReactionRegistry`, to the starting setups in `ArchiveProfile`, or to
the list of icons in `PageAssetGenerator`, write the page's generated icon paths,
registry and setups again:

```bash
swift run like-button-host generate-page-assets docs
```

`-StoreDirectory <path>` as a launch argument, or `LIKE_BUTTON_STORE_DIRECTORY` in the
environment, replaces the store location the application keeps, for that run; neither
is kept.
`LIKE_BUTTON_SETTINGS_FILE` in the environment names a file to keep the settings the
application and the host share, in place of their `settings.json`;
the browser tests use both, and leave a person's store and settings alone.
`swift Scripts/list_panel_windows.swift` reports whether the panel is on screen.

## Layout

| Path | Contents |
|---|---|
| `Sources/LikeButtonCore` | Reaction, item, provenance, an item's kind and site, its description for other programs, the search of items and their export as JSON Lines, capture classification, the store, the move of an item between reactions, its location, its reactions' folders, the registry of reactions a button's are chosen from, a set of them with its code and its templates, and what giving a store a set changes, the style a set is named by, the addresses that tell it and offer it to the application and its reading from copied text, external reactions and their record, the counts of reaction rates and their file, the starting setups and their addresses, and the reading of bookmarks and of sites' exports and their saving into the store; the Tabler font and catalog, and the icons' outlines read from the font; the animals' pictures of Fluent UI Emoji and the set of both; and what differs by platform: image formats, attributes on files, the names every platform takes, a path as the platform's own programs write it, the rename that never replaces, link files, the Trash, a lock two processes share and a Linux account's folders. In seven parts: `Domain` (what a reaction, an item, a set and a starting setup are), `Storage` (the store, as repositories behind `ItemStore`), `Query` (the search of items and the sessions they were saved in), `Import` (the archives the Archive pane reads, and what is already saved), `PlatformFS` (all that differs by platform), `Icons`, and `Pro`, whose `ProCapabilities` is what a private build is given at the composition root (`runApplication(makeProCapabilities:)`): a reader of text found in items, an index kept up to date with the store, and a license, none of which the open build gives. `Resources` holds the fonts and pictures. Foundation only; builds on Apple platforms, Linux and Windows. |
| `Sources/CLinuxFileSystem` | A C header and one function: the Linux file system calls the Swift module of its C library leaves out. Empty elsewhere. |
| `Sources/CWindowsSystem` | The Windows calls the core and the host need, in C: a file's named streams, the rename that never replaces, the Recycle Bin, a registry value and the program that started this one. Empty elsewhere. |
| `Sources/LikeButtonHost` | The browser's native messaging host (`Protocol/`, `Host/`, and `Commands/`): v2 request/reply framing, fetching of images and videos, answers to the extension's requests, OS-locked `settings.json` state, registration with browsers, Model Context Protocol server, store export, and the writing of the page's generated files (`generate-page-assets`). Builds wherever the core does. |
| `Sources/LikeButtonHostCommand` | `like-button-host`, the host as a program of its own, for a platform with no application to be the host, plus `generate-page-assets`, `export`, and `serve-mcp`. |
| `Sources/LikeButtonMacOS` | Organized into `Application/`, `Button/`, `History/`, `Settings/`, `Picker/`, `Icons/`, and `Shared/`: pasteboard reading, floating panel and drop view, history window and thumbnails, Getting Started and the applying of a starting setup, settings panes (the Archive pane among them), reaction picker and button card, reaction/Tabler/Fluent drawing, folder watcher, menu bar item, global hotkey, and the entry points of the host and the store's commands. |
| `Scripts` | Helper scripts, among them `lib/projectMetadata.mjs` and `lib/commandLine.mjs`, `render_icons.swift` (macOS `AppIcon`, page favicon, and extension icons), `package-extension.mjs`, `package-macos.mjs`, `signing-identity.mjs`, `package-linux.sh`, `generate-appcast.mjs`, `write-bluesky-labels.mjs`, `list_panel_windows.swift`, the ESM imports of the Tabler icons and Fluent UI Emoji, and verification (`verify-macos.sh`, `verify-linux.sh`, `verify-windows.ps1`). |
| `.local-ci.json` | What the fleet's Linux and Windows machines run to verify a commit. |
| `Application` | The application target: its entry point, which starts `LikeButtonMacOS` with Sparkle as its updater (`SparkleUpdateDriver.swift`), its `Info.plist` and its icon. |
| `Tests` | The Swift suites: `LikeButtonCoreTests`, `LikeButtonHostTests`, and `LikeButtonMacOSTests`, which is declared only when the package is built on a Mac. |
| `BrowserExtension` | The Manifest V3 extension: `siteScriptCommon.js`, what every script put into a site shares, `hostClient.js` pooled `connectNative` client, context menu, toolbar popup with its Diagnostics, welcome page, `updateCheck.js` (the unpacked copy's reload on a new version), request builders, image-behind-link search, reaction bar with X media resolvers, and external reaction watchers + batched counters + clipboard origin reporter across X, YouTube, Reddit, GitHub, Bluesky, and Pinterest. |
| `TestSupport` | What the two Node suites share: a static server, the finding of Playwright's browsers and the requiring of every test; and `storeRules.json`, the rules of the store that the core's tests and the page's tests each hold their side to. |
| `BrowserExtensionTests` | Node and Playwright tests for the extension, script helpers, Swift↔JS protocol contracts, and native messaging host, plus the extension version record. |
| `docs` | The web page that presents the floating button, six-site reaction archival, privacy model and download state: modular ESM `docs/ui/` components, store rules (`docs/demonstrationStore.js`), generated `docs/reactionRegistry.js`, `docs/tablerIconPaths.js` and `docs/archiveProfiles.js` (the starting setups `docs/ui/profileSwitcher.js` shows under `#profile=`), `docs/reactionSet.js`, `docs/release.js`, and sample media. |
| `PageTests` | Node and Playwright tests for the page, manifest-to-page site parity, and copied passage fragments, plus `reactionSets.json`, the sets the application and the page must both tell alike. |
| `RELEASE.md` | Release packaging, Chrome Web Store submission, and pre-launch checklist. |

## Decisions

- **Gesture:** content is dragged onto the button. This needs no privacy permission.
  Dragging the button onto content is a later tier that asks for Accessibility and
  Screen Recording.
- **Distribution:** direct download, Developer ID signed and notarized, outside the
  Mac App Store sandbox, so the later tier can read other applications' interface
  elements. Until then builds are signed with an Apple Development certificate.
- **Store: the folders are the source of truth.** One folder per reaction, named by its
  emoji and title, and one ordinary file per item, named by the minute it was saved and its title.
  There is no database or index to fall out of step with the folder: the history is
  read from the folders each time anything under them changes, which a file system
  event stream reports whoever makes the change. Hidden files, and anything outside
  the reactions' folders, are not part of the history. Hidden means a name that starts
  with a dot, on every platform, so a store reads the same wherever it is carried.
- **Reactions are folders too.** Every folder of the store that is not hidden is a
  reaction, so the Finder can make, rename and remove them. The hidden
  `.reaction.json` in the folder records its identifier and Tabler icon; the
  identifier survives renaming, so the browser's menus and items still name the same
  reaction. The record is a file, not an attribute on the folder, because a file goes
  wherever the folder does: through an archive, a synchronised folder, or a disk in a
  format with no attributes, to any platform. A folder with no record is read with an identifier made from its name, the
  same in every process, and the application then records it; a copy that repeats
  another folder's identifier is given its own. The order is the hidden
  `.reaction-order` file, one identifier per
  line; folders it does not list follow by name. A picture is the hidden
  `.reaction.png` in the folder, 128 pixels square, and is also set as the folder's
  icon in the Finder. A new store starts with Like, Love, Favorite, Read Later and
  Funny. The button holds at most nine.
- **One process at a time makes a store ready.** A browser starts a host for each
  request, so two can meet on a new store; the second once read it half-made and
  answered with three of five reactions. Making ready is done under a lock: the
  hidden `.store.lock` file, locked through the operating system (`flock`, and
  `LockFileEx` on Windows), which every change to the reactions, their order and their
  groups is made under as well. A store already ready is read without it. The system
  lets go the lock of a process that died, so none is left behind to be removed. The
  lock was first a hidden `.preparing` folder, made and removed, which a process that
  died left for ten seconds.
- **A button's reactions are chosen from a registry, and told by its numbers.** How
  many grades there are between like and love, and whether there is a way to say no
  at all, is a person's choice, so the core holds a registry of reactions to choose
  from (`ReactionRegistry`): 142 entries under eight meanings (approval and
  disapproval, each graded, feelings, purposes, verdicts, topics, animals and
  astrology). The 57 common ones are what is shown before any search, the twelve signs
  of the zodiac and a dozen animals among them; the rest are found by searching, by
  the beginning of a word of a title or keyword, by a meaning or by the emoji itself.
  Few ways to be against are among the common ones, since people seldom keep what
  they dislike: only those with an appeal all the same, for proof, for teasing a
  friend or for the strange (Receipts, F This, Cursed and Clown). The graded
  dislikes and the other verdicts are found by searching, and the Verdicts template
  is made of what is worth bringing up again. A set (`ReactionSet`) is the entries of a
  button in order and a count of the reactions the person made themselves, and its
  code is those numbers with dots between, `1.0.1.2.3.4.5` for the standard set: short
  enough for a web address, and with nothing in it a person wrote, since a reaction
  renamed or made by hand is only counted. An entry's number is its own for good, and
  a test holds every number to its identifier; a number a later version gives out is
  left out of what is read. A template (`ReactionTemplate`) is a set made beforehand,
  of at most nine entries; there are ten, Animals and Astrology among them, and
  taking none is as much a choice.
- **Giving a store a set loses nothing a person keeps.** `ItemStore.apply(_:)` makes
  the entries the store lacks, moves to the Trash the reactions that are entries the
  set leaves out and hold no item, and puts the set's first in the order. A reaction
  that holds something stays, after the set's, and so does one the person made or
  renamed; one renamed still stands for its entry, by its identifier, and one with an
  entry's title stands for it whatever its identifier. The button gains only what it
  has room for, in the set's order, and is never left without a reaction. So a person
  may start from nothing chosen: the standard five a new store is made with go as soon
  as a set without them is given, while they are empty. It is done under the lock a
  store is made ready under.
- **A new button's reactions are asked for, starting from none.** The choosing
  (`ReactionPicker`, in a window of its own, wider than Getting Started so the common
  entries stand six to a row) starts at the templates only where the store is as it
  was made: the standard five and nothing in them. It no longer opens by itself at the
  first launch, where Getting Started offers the starting setups first and leads to it
  by Customize Reactions…. At the templates it starts with nothing chosen, with
  choosing every reaction oneself as the first of them, so going without a template
  is a choice made and not a default fallen into. Nothing is changed until Use These
  Reactions, and with nothing chosen the store keeps its standard five, so the button
  is never without a reaction while a person decides. What can still be chosen is
  asked of the same change the store would make: an entry can be chosen only while,
  with it, everything chosen still fits beside what stays. Use These Reactions is not
  the window's default button, since Return belongs to the search field. A reaction
  that is no entry is still made in the settings, not here; each of the two leads to
  the other, the Reactions pane by its Choose Reactions… button and the choosing by
  what it says when a search finds nothing. The choosing is reached from Getting
  Started and that pane, or by a set offered from elsewhere.
- **A starting setup sets things once, and is offered, never given.** A setup
  (`ArchiveProfile`) is a set of reactions and a value for each of the settings it
  names. Applying it (`ArchiveProfileController`) gives the store its set as Use These
  Reactions does, so nothing a person keeps is lost, and then writes each setting; only
  the identifier of the setup applied last is kept (`LastAppliedProfileID`), for Getting
  Started to mark it and to choose its later steps, and every setting can be changed
  afterwards on its own. The set is given first, and a setup whose set cannot be given
  writes no setting. A setup is offered from elsewhere by the scheme a set is,
  `universal-like-button://profile/` and its identifier, read strictly: an address with
  more than the identifier, or one no setup has, offers nothing. Like a shared set it only
  opens a window, here Getting Started with the setup in a banner, and nothing changes
  until Apply. The page holds the six as `docs/archiveProfiles.js`, written from the
  core's list by `generate-page-assets`.
- **An archive is imported as the browser would have saved it.** A like, a star or a
  Bluesky like read from a site's export is recorded through the store's record of
  reactions given on sites (`ArchiveImportCoordinator`), with the check for one
  already on record made under the store's lock, so an import and the browser cannot
  record one reaction twice, and one recorded by the browser between the preview and
  the import counts as already saved. A bookmark has no site's reaction to stand for,
  so it goes under the button's first reaction and never into a site's folder. What is
  already saved is matched by what the site's reaction is given to as that site's own
  reader of addresses names it (`ExternalReaction.subject(at:)`), so a star named in
  another case is found, and otherwise by address (`ImportDeduplicator`). Nothing is
  dropped unsaid: what names no web page is counted as left out, and an entry that
  cannot be saved is reported with its reason. The history's watcher of the folder is
  paused while an import writes, and what it held back is passed on if the import
  stops partway. X's `like.js` gives no date a like was given, so a like is dated as
  its post was, from the time in the post's number; a number given before X numbered
  posts by time is given the time of the import.
- **A button's style is reckoned from its set, and told by an address that is not
  sent.** What a button is called (`ReactionStyle`) follows from the set alone, by
  rules taken in order: a button mostly of the person's own making is The Original;
  one more than half of whose entries share a meaning is named for it (The Zookeeper,
  The Stargazer, The Collector, The Planner, The Skeptic, The Open Book); then The
  Critic where there are more ways to say no than yes, The Minimalist for two
  reactions or fewer, The Connoisseur for four grades of approval or more, The
  Enthusiast with approval and nothing against, The Judge with both, and The
  Generalist otherwise. Nothing is asked and nothing is kept: change the button and
  its style changes with it. The card (`ReactionCard`) is drawn from the set too, so
  it cannot show what a set does not tell, and it is always light, since it is seen
  where it is pasted. A set is told to others by the page's address with the code
  after `#set=`. A browser does not send that part of an address to the server, so
  the page draws the button in the reader's browser and the site learns nothing of
  it; a link within the page leaves the button drawn. The page holds its own copy of
  the registry (`docs/reactionRegistry.js`) and of the rules (`docs/reactionSet.js`);
  a test of the core holds the first to the registry line by line, and one file of
  sets with their styles, `PageTests/reactionSets.json`, is read by the tests of
  both, so the two cannot come to name a button differently. While the page is not
  published `ReactionSet.publishedPageAddress` is nil and no link is offered, as the
  page itself offers no download it does not have.
- **A shared set is offered, never given.** The application answers addresses of a
  scheme of its own, `universal-like-button://set/` and a code, declared in
  `project.yml`; the page's link to the application is such an address. Any page may
  hold one, and a browser asks before it opens the application, so the address does
  the least it can: it opens the choosing with the set's entries chosen
  (`ReactionPicker.offer(_:)`), exactly as a template is taken, and the store is given
  nothing until the person presses Use These Reactions there. The code is read by
  the same rules as anywhere, so what is not digits and dots within the length a
  code may have is no set, and an address of the scheme that offers none is ignored.
  The page writes its link from the set it read and not from the text of its own
  address. Text a person copied is read the same way (`ReactionSet(text:)`): a code
  by itself, the page's address or the application's, and the clipboard is read only
  when A Shared Button is clicked. A set with no entry of the registry is not
  offered, since there would be nothing to choose, and the page shows no link for
  one. The fixture the page and the core share holds each set's address as well.
- **A folder is listed entry by entry.** On Windows, and by the look of its code on
  Linux, Foundation's listing of a folder with its entries' properties gives up the
  whole folder when one entry goes while it is read. A store read at the moment
  another process removed its lock then looked empty, and a reaction recorded just
  then was refused; a folder of items read while one was trashed looked empty too. So
  outside Apple's platforms the store reads the names alone and then looks at each
  entry, leaving out one that has gone. Windows found this, one run in four, when
  twelve likes were recorded at once.
- **Icons come from Tabler** (tabler.io, MIT licence, notice in
  `Sources/LikeButtonCore/Resources/TablerIcons/LICENSE`): its outline font, drawn
  with Core Text in the application and turned into SVG paths for the browser, so one
  1.9 MB file serves both. The paths for the browser are read from the font's own
  tables by the core, with nothing of the platform, so every platform sends the same
  picture; a test holds each of the set's outlines to what Core Text draws.
  `node Scripts/import-tabler-icons.mjs` replaces the font, and
  the catalog of names and tags, from the unpacked npm packages. Icons are tinted with
  the system's named colours, which follow dark mode; the browser gets their
  light-appearance values. Emoji or icons (`symbolStyle`) lives alongside the rest of the
  shared settings in OS-locked `settings.json`, which the browser host reads directly.
- **The animals are pictures of Fluent UI Emoji.** Tabler, at its latest version, has
  icons of eleven of the registry's forty-five animals, and of nine other permissive
  sets looked at none has a fox, a monkey or a goat. Microsoft's Fluent UI Emoji
  (github.com/microsoft/fluentui-emoji, MIT licence, notice in
  `Sources/LikeButtonCore/Resources/FluentEmoji/LICENSE`) draws every emoji in one
  colour in its High Contrast style, so forty-three animals take their pictures from
  it, each the picture of the entry's own emoji and named `fluent-` and the animal;
  the spider and the deer keep Tabler's icons, since their pictures there are stroked
  and masked and not plainly filled. A picture is kept as the shapes it fills, each
  as path data of absolute moves, lines, cubic curves and closes with its fill rule
  (`fluent-emoji.json`, 154 KB, with the commit it was taken at), which
  `node Scripts/import-fluent-emoji.mjs <checkout> <commit>` writes from a
  checkout of that repository and refuses to write for anything a filled shape cannot
  say. The core reads it with nothing of the platform (`FluentEmojiSet`), writes it as
  SVG for the browser and gives the application its steps to draw; `ReactionIconSet`
  finds an icon by name in either set, and the settings list both. Drawn in a square
  half a unit larger all round than its own 32, a picture stands as large as a Tabler
  icon beside it, with a lighter line. A reaction made by hand with an animal's emoji
  is suggested that animal's picture.
- **The browser learns of changed reactions from a revision.** Every reply from the
  application carries a digest of the reactions as the browser draws them: a 64-bit
  FNV-1a hash, which tells one state from another and needs no library on any
  platform. The
  extension keeps the one its menu was built from for the browser session, rebuilds the
  menu whenever a reply names another, and asks once a minute; the bar on X shows its
  page's copy at once and redraws if the reply differs. Pictures and icons reach the
  browser as `data:` images, which X's pages allow.
- **What is not in a file's name is on the file.** How and when an item was captured,
  and from which application and page, is an extended attribute holding a small
  versioned JSON record; the addresses are also written to the attribute the Finder
  shows as "Where from", as browsers do for downloads. A file without the record, such
  as one put in from the Finder, is still an item: its addresses come from "Where
  from" if a browser wrote them, and its date from when it was put into its folder.
  On Linux the record is an attribute in the `user` namespace, the addresses are the
  two attributes freedesktop.org names (`xdg.origin.url`, `xdg.referrer.url`), and a
  file without a record is dated by when it was made. An item is stored even when the
  file system cannot hold its record, since the content matters more than the record:
  Linux file systems keep as little as 4 KB on a file. On Windows the record is a
  named stream of the file on NTFS, and the addresses are the `Zone.Identifier` stream
  browsers write on a download, so Windows treats a fetched file as it does one of
  theirs.
- **Other programs read the history as one plain record per item, asked for.** The
  attributes on a file are where its origin belongs, but most programs, and every
  assistant given a file, see none of them. `export` and the Model Context Protocol
  server write the same description of an item (`ItemDescription`), as JSON. The
  export is written when it is asked for and to where it is sent, not kept in the
  store: a file there would be read as an item, and one hidden there would fall behind
  the folders, which are the source of truth. The server only reads, since an assistant
  that could remove or move items is trusted further than one that reads them, and an
  item is found among those read by its `id`, never opened by the path given, so
  nothing outside the reactions' folders is reached. A result is given both as text,
  which every client reads, and as structured content, which clients of the
  protocol's later versions read; the protocol's earlier versions are spoken too.
  The item's kind and site, and the words a search looks in, are the history's own,
  moved into the core, so the server searches the same words the history's search
  field does.
- **Each platform's own way is behind one name in the core.** Where platforms differ,
  the core has one type with an answer per platform, and nothing else names a
  platform's interface: `ImageFormat`, `ExtendedAttribute`, `WhereFrom`, `LinkFile`,
  `Trash`, `XDGDirectories`, a path in the platform's own form and the rename that
  never replaces. An image's format is
  judged from the bytes it starts with, the same way everywhere. A new link is written
  as the file its own platform opens, `.webloc` on Apple platforms and `.url`
  elsewhere, and both are read everywhere, so a store carried between platforms keeps
  its links. The macOS targets are declared only when the package is built on a Mac.
- **A name is one every platform takes.** Windows is the strictest about names: it
  refuses `/ \ : * ? " < > |` and control characters, drops a dot or space a name ends
  with, and keeps `CON`, `NUL`, `COM1` and their like for devices. The names the
  application makes follow that everywhere, so a store carried to another platform
  arrives whole: in an item's name a separator becomes a hyphen, a double quotation
  mark a single one, and the rest are left out; a reaction's title holding any of them
  is refused, as is one whose folder would be named for a device. Names are written
  in the composed Unicode form (NFC), and titles are compared and folders ordered in
  it, since Linux and Windows take the two forms of an accented letter for two names
  where a Mac takes them for one. The rules are defined once, in `PortableFileName`.
  A folder named by hand keeps its name, whatever it holds, while only its emoji,
  icon or picture is edited.
- **The store is where the person keeps it.** A new store is `Universal Like Button`
  in the home folder: Downloads, where earlier versions made it, is a folder people
  clear out, and Documents is guarded by macOS and, with iCloud's Desktop and
  Documents on, uploaded, videos and all. The home folder asks for no access and
  synchronises with nothing unless chosen. The application keeps the folder in
  `settings.json` under `storeDirectory` from the first time it runs, and the host
  reads it there. A store an earlier version made in `~/Downloads/ulb` is not looked
  for: looking there asks for access. A bookmark beside the path
  (`storeDirectoryBookmark`) finds a folder moved in the Finder. A chosen folder that
  is missing is not made again, since a store made in its place would take the items
  saved while the disk is away; the standard one is. A change
  of folder opens the application again rather than replacing its store while it runs:
  the history, the button, the settings and the watcher of the folder all read the
  store they opened with. A move onto another volume copies everything first, with the
  attributes recording where each item came from, and removes nothing until every copy
  is made.
- **A store being moved takes nothing.** A move onto another volume can take minutes,
  and a browser starts a host of its own for every request, so an item put into a
  folder after that folder was copied went with the original and was in no copy. The
  process that moves a store keeps a hidden `.moving` file in it, written again every
  two seconds, and nothing is saved, moved, removed or made in a store so marked: the
  button says so in an alert and the host in its reply. The store is still read. A
  marker ten seconds old was left by a process that died and counts no longer: a
  store that takes nothing ever after is worse
  than one half moved. Before the originals are removed, whatever reached a folder
  after it was copied is copied too, for the save that had looked a moment before the
  marker was there.
- **Saves are atomic and never overwrite.** An item is written under the hidden
  `.incoming` folder, then moved into its reaction's folder under the first free name
  (`name`, `name 2`, `name 3`…) by a rename that fails rather than replace a file. The
  application, the browser's helper and the Finder can all add files at once. A save cut
  short leaves its staging folder, which the application removes at launch once it is
  an hour old.
- **A move in the history is the file's move.** Moving an item to another reaction
  moves its file into that reaction's folder, under its own name or the first free one
  after it, by the rename that never replaces; it is what a move in the Finder does.
  One thing differs. A file with no record is dated by when it was put into its
  folder, so a move would bring it to today; the history first writes it a record of
  the date and addresses it was read with, and the item stays on its day. The items of
  a deleted reaction are moved the same way. A record of a reaction given on a site is
  the one item the history does not move: see below.
- **A number key moves, so a move can be taken back, and a removal with it.** A digit
  pressed by accident changes an item's reaction with little to show for it, so the
  history keeps what it changed and Command-Z reverses the latest: a moved item goes
  back under the reaction it left, and a removed item is moved back out of the Trash
  into its reaction's folder, under the name it had or the first free one. Removals
  are kept in the same list as moves, since Undo that passed over a removal would
  reverse something older than the person's last act. The Trash says where it put a
  file on a Mac and on Linux; where it does not, as the Recycle Bin does not, a
  removal empties the list instead. An item renamed or moved in the Finder since, or
  gone from the Trash, is skipped, and the list is not kept when the application quits.
- **A file is taken back out of the Trash by its path.** macOS lets no application
  list the Trash without Full Disk Access, but one that moved a file there is told
  where it went and can move it back: this was tried from a process that could not
  list the Trash. On Linux the record the Trash keeps beside the file is removed with
  it, so no file manager offers to put back what is no longer there.
- **A grouping changes the headings, and by origin the order too.** Days, weeks and
  months only put other headings over the items as they were saved, newest first. A
  site or an application brings its items together, so the order shown is no longer
  the order saved; the origins follow by their newest item, which keeps what was saved
  last at the top, and the items with no such origin come last. The order shown is the
  one the selection, the keys and a review go by, defined once. An item's site is the
  host of the page it was on before that of its own address, without a leading `www.`:
  an image saved from a post belongs to the post's site, not to the server holding its
  file. What was saved from the clipboard has an application on record only where its
  origin was noted (see below), and is otherwise gathered as Clipboard. Under any heading but a day's, a cell gives the date with the time. The
  menu is a symbol, as the Finder's is; the choice is the user default
  `HistoryGrouping`.
- **The history's title, toolbar and search field are the window's own.** The view
  declares them and the system lays them out in the title bar beside the sidebar
  (`sceneBridgingOptions`), so the window has one bar, not a title bar over a header
  of its own, and the search field is the system's, with its clear button and its
  place in the toolbar. The application has no Edit menu to carry Command-F, so the
  window takes the key and gives it to the toolbar's search field. Where a window is
  too narrow for the whole toolbar, the system keeps the search field and puts the
  View menu and Review in the toolbar's overflow menu; Command-R works all the same.
- **The list is the same items in another order, on rows that behave as cells do.** It
  is not a table view: rows and cells take clicks, the drag and the menu through one
  modifier (`ItemInteraction`), and the list's order is one more case of the order
  shown, so the selection, the keys and a review need nothing of their own. The list
  has no headings to gather under, so the grouping applies to the grid alone and its
  choice is dimmed in a list. A heading sorts first the way people look: the newest
  and the largest first, names and origins from the start of the alphabet, reactions
  in the order of the button, kinds in the order of the sidebar. Items equal in the
  column stay newest first, and items with nothing in it (no site, no application, a
  folder's size) come last whichever way it is sorted. Columns that do not fit are
  left out by need (application, size, kind, site, reaction, date) rather than
  squeezed, and a narrower one is never put in the place of one left out. A size is
  read from the file when a row first shows it and kept until the folder is read
  again. The choices are the user defaults `HistoryLayout`, `HistorySortColumn` and
  `HistorySortAscending`.
- **A session is a sitting of saving, and is the same whatever part of it is shown.**
  Saves belong to one session for as long as none comes more than thirty minutes
  after the one before (`HistoryGrouping.sessionPause`); a pause of exactly thirty
  minutes does not end it. Thirty minutes is the common cut for a session of activity,
  long enough to read what was just saved and short enough to keep the morning from
  the afternoon. Sessions are found among all the items, not among those shown: two
  items under one reaction forty minutes apart are one sitting when something saved
  between them under another reaction joins them, and each section and each search
  shows its part under the heading of the whole. Nothing is stored: sessions follow
  from the dates the items already carry (`SessionClustering`, in the core). An item
  imported from an archive carries the date of the like or the bookmark, not of a
  sitting, so it is a session of its own and joins no other. A heading gives the day the session began
  as a day's heading does, then its first and last times, or one time when they are
  in the same minute; past midnight it gives the two times and not the system's two
  full dates. As under a day, a cell gives the time alone.
- **A source is a site, named as the grouping by site names it.** One definition
  (`HistoryGrouping.site(of:)`) says which site an item is of, so the sidebar, the
  grouping and the list's column cannot disagree: the page's host before that of the
  item's own address, without `www.`. Applications are not listed as sources: there
  are few of them and the grouping already gathers by them. An item with no web
  address is of no site and has no row. The sidebar lists the eight sites with the
  most items, since a long history has hundreds, and Show All lists the rest. The
  site being shown is listed whatever its place and stays listed when its last item
  is removed, so the section a person is looking at does not vanish under them and
  Undo brings the item back into view. Nothing is stored: the sites are counted from
  the items each time the folders are read.
- **A review is the history with one item selected, drawn another way.** It keeps no
  list or place of its own: its item is the first selected item of those shown, so the
  sidebar, the search, Quick Look, moves and Undo act in a review as they do in the
  grid, and ending one leaves the grid at the same item. An item moved where it is
  still shown, as among all items, is stepped past; one that leaves the items shown,
  as under the reaction it left, gives its place to the next. Delete alone removes in
  a review, where removing is one of the three answers to every item; in the grid it
  stays Command-Delete. The picture is a Quick Look thumbnail made at 1024 points, a
  still frame for a video, so nothing in it takes the keyboard from the review; Quick
  Look plays the video. The thumbnail cache is held to 512 MB as well as to 500
  pictures, since one of these is some twenty times a cell's.
- **A section with nothing in it is not a history with nothing in it.** An empty
  reaction said what an empty history says, of the button and of some reaction's
  folder, and not which (`EmptySectionNotice`). A reaction given on a site says where
  its records come from, since nothing is dragged onto it. The sidebar lists a kind
  only when there is something of it, as Photos lists its kinds of media, and keeps
  the kind being looked at when its last item goes, for the reason it keeps a site. A
  site is marked with a letter and a colour worked out from its name (`SiteTile`):
  its own icon would have to be fetched, and the history asks nothing of the network.
  The list says today and yesterday by name, as the Finder does, and other days in
  figures. A text in a review is on a sheet, as its cell in the grid is, in the middle
  of its place when all of it can be seen at once: without one, a short text was a few
  words at the edge of an empty window.
- **A review says its keys.** It is answered from the keyboard, and nothing but tool
  tips said so: the numbers were on the reactions' buttons and every other key was to
  be guessed. A line of key caps under the buttons names them; where the window is too
  narrow it leaves out the two that only look at the item, and then goes. Undo is
  named by what it would take back, there and on its button, since a wrong number
  moves an item out of sight and the review goes on without a word. A review begun
  from a menu of the sidebar's takes the keyboard from the sidebar, or no number would
  answer an item.
- **The grid and the review take the keyboard as one view.** When each took it for
  itself, the keyboard stayed with the grid as the review replaced it, and no key
  reached the review.
- **Delete is matched by its character.** The keyboard sends the Delete key as U+007F;
  SwiftUI's name for it, `delete`, is U+0008. A key press compared with the name alone
  is never Delete, and by a test that presses the key in the history's window,
  Command-Delete in the grid did nothing until both were accepted.
- **A drag within the history names its items in a type made from a tag.** The sidebar
  must know which items are dragged, and a drop is handed only data whose type the
  system knows. A type the application declared would be known only where its bundle
  is registered; JSON would collide with a dragged JSON file's own contents. So the
  type is the one the system derives from a file extension no file has, the same in
  every process with no declaration. Other applications ignore it and get the file,
  address or text as before.
- **Deleting moves to the Trash.** Nothing in the application removes an item for good,
  so a mistaken deletion can be put back from the Trash. On Linux the Trash is the
  home trash of the freedesktop.org specification, which file managers show and put
  back from, and on Windows it is the Recycle Bin.
- **Promised files:** when a drag carries both a promised file and image bytes, the
  promised file is stored, since it is the source's original.
- **A cell takes clicks only inside its frame.** An image scaled to fill is drawn
  clipped, but clipping does not limit where it takes clicks: a tall one also answered
  right-clicks on the entry above it, so that entry's Open and Move to Trash acted on
  the tall image. The cell's shape for clicks is its frame, stated once, on the cell.
- **A picture of lines on nothing gets a backing where it would be lost.** A diagram
  in black with no background, saved from a white page, was black on near-black in
  the dark appearance. A picture's thumbnail is measured once, scaled to 32 pixels a
  side: how much of it is drawn, and how light that is (`PictureInk`). Drawn over
  less than six tenths of itself and darker than 0.4, it is given paper in the dark
  appearance; lighter than 0.7, slate in the light (`ThumbnailBacking`). A picture
  only edged with nothing, as one of a window is by its shadow, is drawn over more
  than that and left alone, as is a file's icon, which is made to be seen on anything.
- **Move-only drags are refused**, so a source never deletes its original after a drop.
- **The check mark says stored, and a save that fails says so.** The mark was drawn as
  soon as a drop was accepted, and a failed save was only in the log, so the one time
  the content was not kept looked like every time it was. Whoever stores the content
  now marks the reaction, once the store has it: at once for most content, later for a
  file a drag promises. A save that stores less than it was given is told of in an
  alert with its reason, as a failed change in the history is, shown once the drop has
  been answered so the application dragged from is not kept waiting, and one at a
  time. Where the system refuses Control-Option-Command-L, the General pane says the
  keys do nothing here, where it names them. It blames no other application: with a
  second process holding the same keys, the system refused neither and gave one press
  to both.
- **A click opens the history unless set otherwise.** A click that silently writes the
  clipboard to the history is too easy to make by accident, so saving by click is a
  setting, kept in user defaults under `ClickAction`. The history opens at the clicked
  reaction; the tab selection belongs to the history, not its window, so this also
  works when the window is already open.
- **The button's position is kept in user defaults** under `ButtonOrigin`, not in the
  window system's own frame record, so it can be judged before use: a position where
  less than half of the first cell is on a connected screen is ignored and the button
  starts at its default position. The position is that of the first cell, the one
  drawn while the button is collapsed, and not of the window, which lies to the side
  the button opens to: in a row, to the left where the other cells would not fit on
  the screen to the right; in a column, above where they would not fit below. The
  button is turned only while collapsed, never under the pointer that drags it.
  Whether it opens in a row or a column is kept under `ButtonOrientation`; changing
  it leaves the first cell where it is.
- **A clipboard is saved once per reaction.** A second request for the same clipboard
  contents under the same reaction, such as the second click of a double-click, adds
  nothing; copying again makes the contents new. The record is kept in memory, so after
  a relaunch the same clipboard can be saved once more.
- **Where a copy came from is noted only when asked for, and nothing of the copy is
  kept.** A pasteboard does not say who wrote to it, and by the time a clipboard is
  saved the application in front is the one the person is in now, so the origin of a
  copy can only be had by noting it when the copy is made. That is a watch on what a
  person does, and unlike a reaction given on a site a copy is incidental and often
  private, so it is off until turned on (`notesClipboardOrigin` in `settings.json`). The setting is the
  application's: the switch in the toolbar popup shows what the application says and
  asks it to change, and is not shown where the host says nothing of it, as on Linux
  and Windows, which have no application to save a clipboard. While on, the application looks once a second at the general pasteboard's
  change count, and again whenever another application comes to the front, so a copy
  is noted with the application it was made in even when that one has since left the
  front; it reads the pasteboard's types only to tell what came from another device,
  which no application here copied, and its contents never. The browser extension,
  which hears the setting in every reply, registers `pageCopy.js` while it is on, on
  every site once those are allowed and else on the six it reads anyway; on a copy or
  a cut the script sends the time alone, the service worker adds the page's address
  and title, and the host, another process, passes them to the application in a
  distributed notification and stores nothing. The application takes a page for the
  change it last saw when the two are within two seconds and, where both are known, in
  the same application. One note is kept, of the clipboard as it is now, in memory:
  a new copy replaces it, turning the setting off drops it, and what was copied
  before it was on, or while the application was not running, has no origin on
  record. A saved clipboard then carries the application, the page, and for text the
  address of its passage, a text fragment made at the save from the text being
  saved: a short passage whole, a longer one by its first and last four words. A
  browser finds such words within one block of a page and never across two, so each
  end is taken from one block, which in copied text ends at a new line or, between a
  table's cells, at a tab; and a first block of a word or two, a short heading, would
  be found wherever the page has that word first, so it is given as what stands
  before the passage and the passage is named from the next block. `PageTests` opens
  the addresses of thirteen kinds of passage in Chromium and in WebKit and sees the
  browser go to each. Some sites go to no passage whatever the address, a repository's
  page on GitHub among them, and the same words earlier on a page are found there
  instead: the address then opens the page, at its top or at the earlier place. A
  copy made with a page's own button, which writes to the clipboard without the
  browser's copy event, or with Copy Image, names its application and no page. Kept
  copies, a history of the clipboard itself, were left out: that is a clipboard
  manager, and holds what a person never chose to keep.
- **Commands are in the menu, settings in one window.** The menu bar item's menu,
  which a right click on the button opens too, holds what is done often; what is set
  once is in a Settings window with a pane to each kind, chosen in its toolbar as in
  the system's own applications. Each setting is in one place: how reactions are drawn
  was in the menu and in the Reactions window both. The window is as wide for every
  pane and as tall as the pane shown, growing at the bottom, and the Reactions pane is
  as tall as its reactions. The reactions' rows are not a list's: a list is a table,
  and a table holds a click in a text field back for as long as a double click may
  take, so a click in a name took half a second to be answered. A row is dragged by
  its handle instead, and takes another's place once its edge has passed that row's
  middle. The row dragged is drawn lighter than the rows at rest in the dark
  appearance, where the window's own colour is darker than they are and made it look
  sunk among them. No field takes the keyboard merely because its pane is shown, or
  the first name would be selected and replaced by whatever was typed next. Registering with
  the browsers says what came of it in its
  pane, not in an alert.
- **The application answers the main menu's keys itself.** It lives in the menu bar
  and has no main menu, which is what carries Command-Comma, Command-W and the Edit
  menu's keys to an application's windows; without one, nothing could be pasted into a
  name. It watches for those keys in whichever of its windows has the keyboard. The
  Edit menu's keys are carried out only on a text being edited: with the history's
  items in front, Command-A and Command-Z are the history's own, to select every item
  and to take back a move.
- **The menu bar item is a system symbol, not an emoji.** It is the outlined thumbs-up
  drawn as a template image, so the system colours and dims it with the rest of the
  bar. Its line is semibold, because the regular one goes soft on a display of
  ordinary density, and it is drawn into a flat image first: given the symbol itself
  with a weight, the bar drew only parts of it. The reactions on the button itself
  are drawn in the style chosen for them.
- **Browsers:** Chromium browsers first, through native messaging. A browser starts the
  application's own executable as the host; it writes straight to the store, so the
  application need not be running. The host is a target of its own, with what it
  cannot do alike everywhere given to it: the setting for how reactions are drawn, the
  scaling of a picture, and word to a running application. So the Mac's executable and
  `like-button-host` on Linux and Windows answer the extension from the same code. Safari needs an
  application extension, a sandbox and a signing team, and is not built yet.
- **Extension permissions:** `contextMenus`, `nativeMessaging`, `activeTab`, `scripting`,
  `alarms` and `storage` (`storage.local` holds what the application last said it
  records, counts and notes, and whether the bar is wanted on every site;
  `storage.session` holds the menu revision, the reactions last sent, and the
  in-memory daily seen-post deduplication list),
  plus `host_permissions` for `https://cdn.syndication.twimg.com/*` (for X video
  lookup) and for the sites of the static `content_scripts`, which run only on the six
  named sites below (X/Twitter, YouTube, Reddit, GitHub, Bluesky and Pinterest). Every other site is in
  `optional_host_permissions` and is read only once the person gives the browser's
  leave, for the reaction bar. Without it the extension has no standing access there
  and injects no script: it reads a page once only on click when a reaction is chosen
  under Save image behind link, which is the moment the browser lets it read that tab.
  The application fetches an image by its address; when that fails, for example for
  an image behind a sign-in, a link to the image is stored instead.
- **The reaction bar on every site is asked for once, at install.** A bar that opens
  on a right-click needs a script in the page before the click, and a script on every
  page needs the browser's leave to read every site, which Chrome words as reading and
  changing all data on all websites. That is too much to demand at install for a
  menu that works without it, so it is optional: the welcome page the extension opens
  when added asks once, with a button, since the browser shows its prompt only for a
  click in the extension's own page. The application cannot ask, as it is not the
  browser. Given, the service worker registers `mediaBar.js` on every site but X, which
  has its own, and adds it to the tabs already open; the script keeps the first copy a
  page has. It finds what the browser's menu would name, the selected text under the
  pointer first, then the topmost image or video drawn at the point, then a link, and
  passes over a field being typed in and a video whose file only its page can read.
  The popup's switch hides the bar without revoking the leave, since a leave the
  browser has given cannot be taken back in part while one host stays required;
  revoking it in the browser's settings removes the bar too.
- **Whether the reaction bar is a row or a column is the application's setting.** It
  is kept in `settings.json` as `reactionBarOrientation`, apart from the button's
  (`ButtonOrientation`, in the application's preferences), since the button
  stands at the edge of a screen and the bar opens at the pointer beside the
  browser's own menu. As with the record, the extension keeps no copy: every reply of
  the host says `reactionBarOrientation`, the bar lays itself out as the reply to its
  request for the reactions says, and the popup's choice asks the host to change it
  with `set-reaction-bar-orientation`. An application from before the choice says
  nothing, and the bar stays a row. The application and `like-button-host` alike write
  it beside the record, each setting under the file's lock with the others as they
  were.
- **Site scripts and X's media bar.** A bar that opens on a right-click needs a script
  in the page before the click, so `xDom.js` and `mediaBar.js` run on x.com, twitter.com
  and their `mobile.` hosts, and nowhere else. It only listens for the right-click and
  adds the bar; it cancels and stops nothing, and a click counts only when the person made
  it, not the page's own script. Besides the six sites, the one host the service
  worker may read via `host_permissions` is X's embedding service, to find a video's
  file. Images and videos
  are saved only from X's two media hosts. The record of reactions is the other standing
  access: `reactionWatcher.js` and one script to a site run on X, YouTube, Reddit,
  GitHub, Bluesky and Pinterest, each on its own site's hosts alone and none of them
  asking to read any other. That is what recording by default costs: a script cannot be
  added to a page after the click it is to notice, so each site is named in the manifest,
  and the browser says so when the extension is installed or a site is added. The scripts
  look at nothing until the application has said that it records a reaction, nor while
  its record is turned off. An update or reload of the extension cuts the scripts of
  the tabs already open off from it, and the browser adds the new ones only to pages
  opened later, so a tab left open would record nothing until reloaded. When the
  extension is added or updated, the service worker puts the scripts into the tabs open
  on the six sites itself, which is why those sites are host permissions as well as
  content-script sites; Chrome warns of them alike, so the warning at install is the
  same. Each script runs whole inside a function of its own, so a page that holds a
  copy cut off and a new one records once. When a page is opened or shown again, it has the service
  worker ask the application how the setting stands, and says nothing of the page in
  asking.
- **A reaction given on a site is recorded, not saved.** A like on X is an external
  reaction: one a person gives with a site's own control. An external reaction is one
  gesture on one site, named by both (`x-like`, `reddit-upvote`), and each has a record of
  its own: a like and a bookmark of one post are two items in two folders, and an item
  says which it is the record of (`externalReaction` in its record) wherever it is
  moved. Nothing is folded together in the store; what a person wants seen together
  is for the history to show together. What is kept of it is a copy of what was
  reacted to where one can be had (see below), and otherwise a link. The time is the
  item's date. The title is what X titles the post's page with: the author's name and
  the post's text. The place is two addresses the record already had names for. A
  link is the post's own address in one form (`https://x.com/author/status/number`),
  and its page is where the like was given, a list or a search, left out when it is
  the post's own page. A copy's page is the post's own address, by which its record
  is found again, and its source is the address its file was fetched from; where the
  like was given is not kept of a copy.
- **An external reaction has a folder of its own, which is not on the button.** It is
  a reaction's folder like any other, so the Finder shows it, it can be renamed, and
  items move out of it as files do. Its `.reaction.json` names the external reaction
  it holds the record of (`"external": "x-like"`), by which the application finds it
  whatever it is called; with that, it is left off the button, out of the menus and
  out of the browser's reactions, takes none of the nine places, and nothing is saved
  under it by hand. The folder is made at the first reaction recorded, not with the
  store, so a store that never has one given has nothing new. It is made whole under
  `.incoming`, record and all, and moved into place in one step, under the lock a new
  store is made under: a host is started for each like, and no reader may take a
  folder half made for a reaction of the button. A version from before this reads it
  as an ordinary reaction.
- **A reaction counts when the person's own gesture is followed by the control
  changing over.** The watcher reads a control at a real click on it, or at the key a
  site gives the gesture, and again a second or two later; it reports a reaction
  given or taken back only when the control then says the other thing. So nothing is
  reported for someone not signed in, whom a site only asks to sign in; for a click a
  page's script made; or for a thing reacted to before the page showed it. A
  reaction a site shows and then takes back after that, as when its server refuses,
  is recorded all the same. Where a control's state cannot be told, nothing is
  reported. When a site changes its pages, reactions go unnoticed there until its
  script is brought up to date; nothing false is recorded meanwhile.
- **Each site's script says how that site's controls are known, and one watcher does
  the rest.** The watching, the setting, the wait and the report are the same on
  every site (`reactionWatcher.js`); a site's own script holds only what differs: how
  a control is recognised, how it says whether the reaction is given, and what it is
  given to. The tests answer the browser for each site themselves, with pages laid out
  as the real ones were seen. Each site but Reddit was read signed
  in, in the owner's own browser with the extension loaded, and on each of those five
  a reaction was given, to something of Anthropic's where there was any, and was
  recorded, and withdrawn when taken back:
  - **X** gives its pages' parts no lasting names. Two layouts are read: one with
    `data-testid` on each control (`like` and `unlike`, `bookmark` and
    `removeBookmark`) and a `time` element in the link to a post, which is what a
    browser signed in was shown, and one shown to a browser not signed in, where a
    control is a plain button whose `aria-pressed` gives its state and whose icon is
    named (`icon-heart`, `icon-bookmark`), and the time of posting is a plain link. A
    like and a bookmark were each given and taken back.
  - **YouTube**: the like control under a video, the one over the player and the one
    beside a Short are buttons inside `like-button-view-model`, with `aria-pressed`,
    which was read `true` on a video already liked. The video is known by the page's
    address, a Short included. A like of a comment is not a like of the video. A like
    was given and taken back.
  - **Reddit** could not be opened: both browsers these were checked with refuse the
    site. Its current layout is read as others' published code reads it: a post is a
    `shreddit-post` element carrying its address and title, with a `button[upvote]` in
    the element's own tree. How that layout marks a saved post is not known, so a save
    is noticed only on old.reddit.com, whose layout (`.thing`, `.midcol`,
    `.save-button`) has not changed in years. A vote on a comment is left alone.
    Nothing of this was seen.
  - **GitHub**: on a repository's page the control is the button named `star-button`,
    which says "Star" with the outlined star and "Unstar" with the filled one; not
    signed in, the same name is on a link to sign in. Lists of repositories, the page
    of one's own stars among them, hold two forms in a container marked `on`, each
    naming its repository. Signed in, the page says what the repository is for in its
    title alone, so the record's title is read from there. A star was given and taken
    back.
  - **Bluesky**: controls named `likeBtn` and `postBookmarkBtn` inside an element
    named for the post's author. Every button there carries `aria-pressed`, which says
    only whether it is being pressed, so the state is read from what the control says.
    What it says in each of the 53 languages Bluesky ships is in `blueskyLabels.js`,
    written by `node Scripts/write-bluesky-labels.mjs` from the translation catalogs
    of Bluesky's own source, with the commit they were read at; run it again when
    Bluesky's translations change. Each translation is a pattern matched against the
    whole label, its words as they are and anything in place of the count of likes,
    since a label of one state may begin as the other's does ("Gefällt mir" and
    "Gefällt mir nicht mehr"). A label is taken to say a state only when it matches
    that state's patterns and none of the other's, so in a language Bluesky does not
    ship, and in any whose two labels could be read alike, nothing is reported. Only
    the English labels have been seen on the site. A post is told from one it
    quotes by its author and by which link says only a time. A post was saved and
    unsaved, and "Unlike" was read on posts already liked; no like was given, Anthropic
    having posted nothing there.
  - **Pinterest**: the Save control is a button in an element named
    `quick-save-button`, on a pin in a list and beside the pin a page is of, and says
    "Save", then "Saved" once the pin is saved. The pin a page is of is laid out in
    `closeup-body`, itself an item of the grid the pins under it are in, with its
    picture in `closeup-image-main`. The first script, written from a page not signed
    in, knew none of these names and would have recorded nothing. One pin was saved
    from a list and recorded as its picture; a save beside the pin a page is of was
    read and not made. A pin saved by choosing a board from the list beside the
    control, and a pin taken off a board, which is done in a dialog, are not noticed.
    The control is read in English alone: Pinterest's translations are not published,
    and in another language nothing is reported. The page says so.
- **A record keeps a copy of what was reacted to.** A person who records everything
  they react to means to keep it, and a link keeps nothing once a post is deleted, an
  account is suspended or a pin's page goes. So the record is the thing itself where
  it can be had: first the post's pictures and videos, each an item, up to four (as
  many as X and Bluesky let one post show); where none can be fetched, a post's words,
  in a `.txt` file named for the post; and only where neither can be had, a link. A
  pin is its picture. A video on YouTube, on Bluesky or on Reddit is streamed in
  pieces and is no file to fetch, and a repository on GitHub has no picture to keep,
  so those are links. The copies follow the record's own switches; there is none of
  their own. Each site's script describes what the post shows, as the page draws it
  when the reaction is given:
  - **X**: pictures from `pbs.twimg.com` under `/media/`, asked for at the size they
    were posted, as the bar asks; a video plays from a `blob:` address, so its best
    MP4 file is found from X's embedding service, as the bar finds it. Seen without a
    sign-in, a video's still image is itself a `/media/` picture,
    so it is taken for the video and not kept apart; a link's card (`/card_img/`) and
    an author's picture are not the post's, nor is a post it quotes, drawn inside it as
    an element that acts as a link. An emoji in the text is a picture whose `alt` is
    the emoji, and the words keep it. A line is begun only where the page draws an
    element as a block: signed in, X puts a mention in an element of its own drawn
    inline, and the first words kept broke the line there. A
    long post liked in a list keeps the part X shows there, before "Show more".
  - **Bluesky**: pictures from `cdn.bsky.app` under `/img/feed_thumbnail/`, fetched
    from the same address under `/img/feed_fullsize/`, which is the size posted. Seen
    without a sign-in, a post it quotes is drawn in an element
    named "Post by" its author, and a link's card is a link to another site; neither's
    pictures are the post's. That name is written into Bluesky's source in English and
    is not translated, so it is the same in every language.
  - **Reddit**, unseen as the rest of its script is: a post of one picture says so
    (`post-type="image"`) and gives the picture on `i.redd.it` (`content-href`, or
    `data-url` on old.reddit.com); a post's words are the `text-body` slot, or on
    old.reddit.com the text shown under the post. A gallery is kept as its words or a
    link.

  The application fetches every copy, together, in the 20 seconds a fetch has, and
  only from the host the site serves that kind of thing from (`ExternalReaction.copy`);
  an address from anywhere else is left out. A copy's page is the post's own address,
  by which the record is found again when the reaction is given twice or taken back.
  The words are the post's as its page shows them, line breaks and all.
- **A reaction taken back withdraws its record.** The record goes to the Trash, from
  where it can be put back, so a folder says what is liked on X, or starred on
  GitHub, as far as this browser saw. A thing is matched by what names it whatever
  form its address takes: a post's number, a video's identifier, a repository's
  owner and name. What a person filed under a reaction of the button is theirs and
  stays, and a post already on record is not recorded twice.
- **Everything is recorded unless it is turned off, and one switch turns all of it
  off.** A person who installs this means to keep more of what they react to, so the
  record of every gesture is on from the start, and a gesture added later is on when
  it arrives. That makes the way out the thing to get right: one switch over every
  record, a step from anywhere (the menu bar's menu, the head of the Browser pane,
  the toolbar popup), and a notice in the Browser pane, where the browser is
  connected, which says once that reactions are recorded and offers Don't Record
  beside Keep Recording. The setting is kept as that one switch and the gestures
  turned off, not as the gestures turned on, which is what makes a new one on by
  default; the one switch off leaves each gesture's own as it was. The record was
  first off until turned on, one switch to a gesture. That earlier setting is not
  read: whoever had turned likes on has them on still, and whoever had not is told by
  the notice.
- **What is recorded is the application's setting, and the browser's switches only
  set it.** The switches are in the Browser pane of the settings and are kept in
  `settings.json`, the one file the application and the host share on every system,
  with the store's folder, the symbol style, the reaction bar's layout and whether a
  copy's origin is noted. The application's own preferences keep only what is the
  application's: where the button stands, what a click does, how the history is laid
  out. Settings an earlier version kept in those preferences are not read. The host,
  the same executable on a Mac, reads the file for each
  request: it refuses to record or withdraw what is turned off, says in every reply
  how the setting stands (what is recorded, the one switch, and each gesture's own),
  and sets the setting when a switch in the toolbar popup asks, telling a running
  application, whose own switches follow. An application from before the one switch
  says only what it records; the popup then leaves that switch unusable and says to
  update.
  The extension keeps no setting. It stores what the application last said, because
  the script in X's pages cannot ask the application itself; every reply brings that
  copy up to date, and a page asks anew when it is opened or shown again, so a record
  turned off in the settings stops on coming back to the browser, and at the latest
  with the next like, which the application refuses. The popup's switches show what
  the application says and cannot be used while the application is not connected.
  The setting was first the browser's own, one to each profile, and the application
  knew nothing of it: a person looked for it in the application, and it was not
  there. The file is in a directory of its own where programs keep their settings,
  and `like-button-host`, which has no application beside it, keeps it there too. The
  script on X's pages looks at no click while the record is off, and the service
  worker refuses whatever comes from a private window. The toolbar button shows a
  mark for a moment when a like is recorded or withdrawn; nothing is drawn on X's own
  page.
- **What was liked is in the history with what was saved.** A record's items are
  among All Items, the kinds, the sources and the sittings as any other item is, each
  at the time it was given, and under their own reaction in the sidebar's Given
  Elsewhere besides. They were first kept under that reaction alone, so that an
  evening of likes would not bury the saves; a like then showed nowhere a person
  looks for what was just recorded, and read as nothing having happened. A link is
  called by its own title before its page's, as its file is named.
- **A record filed under a reaction of the button is copied, and shown once.** Filed by
  a drag, a menu or a number, a record was first moved, and the record then no longer
  held all that was given on the site, nor found the item when the reaction was taken
  back there. So the history copies it instead, by the rename that never replaces, with
  its date and provenance, and its menu says Copy To; a selection that also holds
  items saved by hand moves those and copies the records, and one Undo takes back
  both, the copies to the Trash. The copy is the person's own and stays when the
  reaction is taken back. A thing filed would then show twice wherever the two are
  shown together, so outside the record's own section, and its group, the copy stands
  for the record: the two are known as one by the reaction given, the moment and what
  they are of, all of which a copy keeps. Only the history copies: a move in the
  Finder is a move, and the record then loses the item, as before.
- **Records are shown together as a group, and stay apart on disk.** Every gesture on
  every site is recorded under a reaction of its own, which keeps what was done
  exactly; nine rows of them is more than most people want to look at, so a row
  dragged onto another shows the two as one group, and its menu parts them again. A
  group is only which reactions are shown together, kept in the store's hidden
  `.reaction-groups` file beside the order of the button: no folder is merged and no
  item moves, so each item still says where it was given and how, a reaction taken
  back on its site still finds its record, and parting a group loses nothing because
  nothing was joined. A group is named for what its reactions share, the gesture
  ("Likes") or the site ("X"), and otherwise for the first of them and how many more;
  under that name each row says only what sets it apart, the site or the gesture.
  Only these reactions are grouped, with each other: the button's are what a person
  files under, each in its own place. The file may list a reaction whose folder is
  gone; the group is shown without it, and has it back if that reaction is recorded
  again. A group is closed until it is opened, and opens by itself while the window
  shows one of its reactions, so the row of what is shown is never out of sight.
- **The count of posts seen is off until turned on, and keeps numbers alone.** The
  record of reactions is on by default because it keeps what a person chose to keep;
  the count is of what they look at, so it waits to be asked for. A post is counted
  by the address its reactions are given to, so that the two sides of a rate are of
  the same things. Its address goes from the page to the service worker, which tells
  a post seen again from a new one with a list kept in the browser's session storage,
  in memory, and sends the application a count for each day and site every half minute
  or so; the application never sees an address. A browser restarted the same day
  forgets which posts it saw, so a post seen before and after counts twice. A count
  is refused for a day more than a week back or after tomorrow, or of more than ten
  thousand posts. The counts are kept beside the settings and not in the store, since
  the history watches the store's folder and would be read again each time. Only X,
  Bluesky and Reddit count posts: a video on YouTube, a repository on GitHub and a
  pin on Pinterest are not seen in a list the way a post is, and their rate would
  not mean the same thing. Each site's own layout decides what a post is, so the
  count is as good as the script that reads it; on Reddit that script has never been
  checked on the real site.
- **The menu names what it saves.** Each kind of content has its own heading or nested
  menu, shown only where the browser reports that kind, and the chosen item alone
  decides what is stored; nothing is substituted for it.
- **One top-level menu.** A browser given several top-level items wraps them in a menu
  of its own, one level deeper. An image, a selection and a page list their reactions
  directly. A link is always nested, because a browser cannot be told "a link that is
  not an image": listed directly, a linked image would show every reaction twice.
- **The image behind a link is a stated guess.** A page that covers an image with
  another element gives the browser only the link. Save image behind link then
  searches the page for the image. The browser does not say which element was clicked,
  so every link with the clicked address is considered: a link's images are the image
  elements inside it, or failing those the background images inside it, or failing
  those the images its box overlaps; images on screen are preferred, and the largest
  wins. When no image is found, or the browser refuses
  the search, nothing is stored and the toolbar button says so; the link is never
  stored in the image's place. An image covered by an element that is not a link is
  out of reach: the browser then offers only Save page.
- **A video is kept as a file when its address serves one.** The application fetches
  it as it does an image, recognises MPEG-4, QuickTime, WebM and Matroska from the
  first bytes, and names the stored file itself. A streamed video has a `blob:`
  address that names nothing outside the browser, so the page it plays on is stored
  as a link. A video that cannot be fetched is stored as a link to it. In both cases
  the toolbar button says a link was saved.
- **A fetch has 20 seconds and a size cap** (50 MB for an image, 250 MB for a video,
  enforced while downloading). The browser kills the application's process the moment
  the extension's worker stops, which was observed by stopping a worker under a
  running request, so a longer fetch could end with nothing stored and nothing said.
  A fetch that runs out of time stores a link.
- **The two setup steps work in either order.** While the application is not registered
  the menu says so and the extension looks again every half minute, when its menu item
  is clicked, and when the toolbar popup opens.
- **An unpacked copy reloads itself on a new version, not on a changed file.** The
  files of a working directory pass through states that do not run, and a reload onto
  one would leave no worker to reload again. The version in `manifest.json` is raised
  by one command when a change is complete, and
  `BrowserExtensionTests/extension-version.json` records a digest of the files it was
  given to, so a test fails when a file changes and the version does not. The reload
  waits while a save is in flight or the toolbar popup is open, since it would kill
  the save. A copy installed from a store or a package never reloads itself: the
  browser updates those. A version raised over files that do not run still needs
  Reload pressed by hand.
- **The web page is a working copy of the button, not pictures of it.** The page in
  `docs/` floats the button over itself; whatever is dragged onto it, from the page or
  from outside, is filed in a folder listing and a history drawn in the page, by the
  application's own rules for names (`docs/demonstrationStore.js`). It starts with
  three examples so that it reads without being used. Selecting a sample and then a
  reaction does the same without a drag, for touch screens and the keyboard. Nothing
  dropped leaves the page's memory. The rendering tests' pictures are not used: they
  show made-up content, and the pictures of real use show personal items.
- **The page is served from `docs/` on the main branch**, which GitHub Pages does
  without a workflow; it has no build step, loads nothing from another site and sets
  no cookies. Its icons are outlines taken from the application's copy of the Tabler
  font by `swift run like-button-host generate-page-assets docs`, thirty-six of them, so the page does not
  carry the font.
- **The page never invents a download.** `docs/release.js` holds the version and the
  addresses of the disk image, the extension's page in the Chrome Web Store and the
  source. An address that is null shows its control as unavailable with a sentence
  saying it is not published; a test holds the version and the minimum macOS to
  `project.yml`. The page is to be published when a notarized disk image exists.
- **Linux and Windows are verified on the fleet's machines, from a pushed commit.** The
  Mac cannot run either, and a container shares its kernel and file system with
  neither a Linux desktop nor Windows. Each machine checks out the commit and runs its
  script; the first run on real Linux found the half-made store above, which the
  container never had. There is no hosted workflow. On those machines every test is
  required: a test passed over for want of the host or of a browser is reported apart
  from a failure and the run ends well, so a machine that lost its browsers would have
  verified nothing and said all was well. The page's tests run there too, and their
  first run found what a Mac never showed: the page draws icons, not emoji, on a system
  that is not Apple's, and a journey had Apple's emoji written into what it expected.
  A journey that depends on the visitor's system now says which system it is.
- **Requests from the browser are untrusted:** only `http` and `https` addresses are
  accepted, and no request can name a file on the machine. The copy a record keeps is
  fetched by https only, and only from the host its site serves pictures or videos
  from, so a page's script cannot have the application fetch anything else.
