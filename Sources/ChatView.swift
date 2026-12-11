//
//  ChatView.swift
//  The chat: transcript, live stream, composer. One screen, no tabs.
//

import PhotosUI
import SwiftUI

/// How tall a block's folded-away content may get before it scrolls inside
/// itself. A FRACTION of the screen rather than a number of points, so it is the
/// same share of the transcript on every device: 0.4 is under half, which keeps
/// the chip above it, the text around it and the composer at the bottom in sight
/// together - such a block is a detail of the answer, never the page.
///
/// File-level because TWO views need it - a command's box and a recall's pasted
/// memory (Alex, 2026-11-01: "recall chip has no height limit") - and a rule two
/// views share belongs inside neither of them.
let blockCap: CGFloat = UIScreen.main.bounds.height * 0.4

struct ChatView: View {
    @StateObject private var api = BishopAPI()
    @State private var events: [ChatEvent] = []
    @State private var draft = ""
    @State private var attachments: [(path: String, name: String)] = []
    @State private var picker: [PhotosPickerItem] = []
    @State private var showStats = false
    @State private var showLevels = false    // the effort chip's popover
    @State private var fullPicture: String?
    @State private var path: [ChatView.Screen] = []   // what the back menu pushed
    @State private var request: MenuRequest?  // what a menu row asked for; see carry(_:)
    @State private var doomed: String?        // a chat the drawer asked to remove, awaiting a yes
    @State private var doomedTitle = ""       // ...and its name, so the alert says WHICH chat
    @State private var sidebar = false        // the drawer: chats, New chat, Settings
    @State private var info = false            // the chat-info sheet (directories, restore points)
    @State private var mine: UUID?            // a just-sent message, to be put at the top
    @State private var content: CGFloat = 0   // how tall the transcript is
    @State private var slack: CGFloat = 0     // gap that holds height a folded row gave back
    @State private var rowsSeen: CGFloat = 0  // the rows' height at the last measurement
    @State private var viewport: CGFloat = 0  // ...and how much room it has
    @State private var following = true       // follow the newest text: the reader is at the bottom
    @State private var belowFold = false      // ...and the newest text is below the fold right now
    @State private var dragging = false       // a finger (or its momentum) is moving the transcript
    @State private var placing = false        // a just-sent message is on its way to the top
    @State private var geo = ScrollGeo()      // the scroll's raw numbers, for the debug strip
    @FocusState private var typing: Bool      // the composer's focus, so send() can drop the keyboard
    @Environment(\.scenePhase) private var scene   // foreground/background, reported to the Mac

    /// True when the system is putting the bar on a display EDGE (a vertical bar).
    /// Written by `barProbe`, not read from the environment directly: see the note
    /// there for why it cannot be an @Environment property on this view.
    @State private var vertical = false

    /// The WINDOW's size, in points - not a screen's.
    ///
    /// `UIScreen.main` is ambiguous on a device with two displays (the iPhone Duo
    /// has an outer 466x678 pt and an inner 669x951 pt), and Apple deprecates it for
    /// that reason. The full-width frames here were sized from it, so they could be
    /// the OUTER screen's width while the window was already the INNER one - which
    /// is exactly the two symptoms Alex photographed on 2026-12-05: prose clipped at
    /// the LEFT edge on the outer display (a frame wider than the window, centred,
    /// its left column off the screen) and a dead field right of the chat on the
    /// inner one. The window is the truth; the screen is a guess.
    @State private var window: CGSize = .zero

    /// Reports whether the bar is on a display edge - the one honest way to ask on
    /// the SDK we have.
    ///
    /// `toolbarVerticalEdge` is iOS **27.1**+ (the CI compiler says so: "only
    /// available in iOS 27.1 or newer"), and an `@Environment` property is stored
    /// state, which cannot be `@available`-gated. So the read happens in a tiny child
    /// view that IS gated, and it hands back a Bool. Below 27.1 nothing goes vertical,
    /// so the initial `false` is the correct answer there, not a guess.
    private struct barProbe: View {
        let report: (Bool) -> Void
        var body: some View {
            #if compiler(>=6.2)
            if #available(iOS 27.1, *) {
                Probe(report: report)
            }
            #endif
        }

        #if compiler(>=6.2)
        /// The whole TYPE carries the availability, not the call site: the property
        /// below is a stored @Environment member, so the struct that declares it is
        /// what has to be 27.1-only. An `if #available` where it is USED does not
        /// reach this declaration (CI proved that: the same error, one line down).
        @available(iOS 27.1, *)
        private struct Probe: View {
            let report: (Bool) -> Void
            @Environment(\.toolbarVerticalEdge) private var edge
            var body: some View {
                Color.clear
                    .onAppear { report(edge != nil) }
                    .onChange(of: edge) { _, now in report(now != nil) }
            }
        }
        #endif
    }

    /// NO WIDTH RULE, and that is the final answer after three tries in one evening.
    ///
    /// The transcript, the stats strip and the composer are all `.frame(maxWidth:
    /// .infinity, alignment: .leading)`. Nothing is capped and nothing is centred, so
    /// the content fills exactly what its parent offers.
    ///
    /// The history, because each step broke something the last one fixed:
    ///  1. a fixed 600 - chosen for a 669 pt assumption about the Duo's inner display
    ///     that was itself wrong (it is 951 pt wide unfolded);
    ///  2. `.frame(width: UIScreen.main.bounds.width)` - a FORCED width, measured from
    ///     the wrong screen on a two-display device, and then from inside a ZStack whose
    ///     `ignoresSafeArea` sibling made it report the whole display; the lid stayed
    ///     951 pt wide in a 474 pt Split View window and every line lost its first
    ///     characters ("Two things" read "o things");
    ///  3. `.frame(maxWidth: readingWidth)` with a reading cap and a centring frame -
    ///     which filled correctly on the inner display but CENTRED the column inside a
    ///     wider box everywhere else, so the outer display and Split View grew a
    ///     left-and-right margin they never had (Alex, 2026-12-05 23:55).
    ///
    /// The lesson is the whole reason the two probes above (`window`, `barProbe`) are
    /// still here: on this device a number read from the wrong place is worse than no
    /// number at all, because a wrong width does not look like a bug - it looks like a
    /// margin.

    var body: some View {
        // The bars hang off the SCROLL VIEW itself, via safeAreaBar - see
        // BarsOverTranscript. Inside a VStack the transcript stopped at their
        // edge, so nothing ever scrolled under the glass and the glass itself was
        // impossible to see; only a direct child can be pinned like this and get
        // the scroll edge effect (the frosted band under a bar).
        // The stack wraps the WHOLE screen, bars included: Settings is pushed onto
        // THIS stack, and the header (which holds the drawer button) hangs off the
        // scroll view through BarsOverTranscript - a stack around the transcript
        // alone would leave that header outside it.
        //
        // The push is driven by `path`, not by a NavigationLink in the drawer: a
        // NavigationLink inside a list of rows highlights its row and pushes
        // NOTHING (watched on the simulator, twice) - a row can only report where
        // to go, and the path is the state that actually goes there.
        // The drawer is BEHIND the chat, and the chat is what moves: Alex, on the
        // panel over the chat - "it draws menu on top of chat but it should look
        // oposide, chat should slide to right to reveal menu". So the chat is the
        // sliding LID here, not a thing the panel covers, and the drawer is revealed
        // at the left edge as the chat slides off to the right.
        ZStack {
            // Laid out FIRST, so it is UNDER the chat, and at its full width whether
            // it is open or not: a width that existed only while open would make the
            // whole screen re-lay-out at the end of every close animation.
            drawer
            NavigationStack(path: $path) {
                transcript
                    // The top bar is the SYSTEM's now (see `chatBar`), so this
                    // modifier carries only the bottom one: the composer is not a
                    // navigation bar and must not be moved to the screen's edge.
                    .modifier(BarsOverTranscript(glass: glassBar, bottom: bottomBars))
                    .toolbar { chatBar }
                    // The bar's symbols are white on the app's black, as the
                    // hand-rolled row had them (`.tint(glassBar ? .white : .gray)`).
                    // A standard bar falls back to the system accent - blue - which
                    // on a black page reads as a link, not as a control.
                    .tint(glassBar ? .white : .gray)
                    // Inline, not large: the title is a caption on this screen and
                    // a large title would push the transcript down a row and change
                    // the bar's height between the two displays.
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationDestination(for: Screen.self) { s in
                        switch s {
                        case .settings: SettingsView(api: api)
                        case .jobs: JobsView(api: api, open: { sid in
                            // A run's transcript IS a chat, and the chat is the ROOT of
                            // this stack: opening one means clearing the pushed screens
                            // and asking the chat to load that session - which is one
                            // outline of the app, not two that could disagree about
                            // what a session is (see carry() and open()).
                            path.removeAll()
                            Task { await open(sid) }
                        }, openJob: { path.append(.job($0)) })
                        case .job(let id): JobDetailView(api: api, id: id)
                        }
                    }
            }
            // The whole stack is a LID on the screen - its own black covers the
            // drawer on every edge - so it is the lid, and only the lid, that moves.
            .background(Color.black)
            // The chat slides right by the drawer's width, which is exactly what
            // makes the drawer's whole width visible at the left and the remaining
            // strip of chat (screen - drawerWidth) a fixed share of the screen on the
            // right. The chat's own right-hand edge is off screen while it is open,
            // which is the point of a lid.
            .offset(x: sidebar ? drawerWidth : 0)
            // Dragging the chat aside is the same gesture the panel slides with, so
            // it is the chat, not the drawer, that knows whether a finger is on it.
            .gesture(slide)
            // ...and a tap on the chat closes the panel. Before this it was the
            // scrim's tap that did that, and there is no scrim any more: the tap is
            // simultaneous so a tap meant for a chip in the transcript is not
            // swallowed by it.
            //
            // ENABLED ONLY WHILE THE DRAWER IS OPEN, and that is not a refinement - it
            // is the fix for a real bug. A whole-screen `simultaneousGesture` on this
            // stack swallows the taps meant for a Form's OWN buttons; measured on the
            // simulator: with it always on, a tap on JobsView's Save and on the Settings
            // screen's button did NOTHING (no request left the app, the button never
            // highlighted), and the very same tap worked the instant the gesture was
            // removed. The button and the gesture both want the single tap and the
            // ancestor wins.
            //
            // Its one job is to close the drawer, which only matters while the drawer IS
            // open, so `including:` is the right instrument rather than an animation
            // trick: with the drawer closed the mask is .none, the gesture is not
            // installed, and a Form button is left alone.
            .simultaneousGesture(TapGesture().onEnded { open(false) },
                                 including: sidebar ? .all : .none)
            // A shadow off the chat's leading edge separates the two layers - it is
            // only drawn while the panel is open, or it would ring the closed chat's
            // screen edges too.
            .shadow(color: .black.opacity(sidebar ? 0.55 : 0), radius: 18, x: -8)
            // Framed to the screen before the z-order is set: a ZStack child takes
            // the size of the LARGEST child, and an offset one reports the screen
            // plus its own offset, which would leave the drawer's layer covering the
            // right-hand part of the chat.
            //
            // THE WINDOW, not the screen: see `window`.
            //
            // A MAXIMUM, not a fixed width, and that distinction is the fix for a
            // feedback loop I built in Step 1. `.frame(width:)` FORCES that width
            // even when the parent offers less, so the lid stayed as wide as the
            // widest pose it had ever seen: measured on Alex's side-view screenshot
            // (2026-12-05), a 473 pt app window carried a 951 pt lid, so every line
            // started mid-character and the first 478 pt of it were off the edge.
            // The probe below measures this ZStack, and this frame sizes it, so a
            // forced width can only ever ratchet up. `maxWidth` clamps to whatever
            // the parent offers, so the lid follows the window both ways.
            .frame(maxWidth: window.width > 0 ? window.width : .infinity)
            .zIndex(1)
        }
        // Where the window's size is read - ONCE, and it is a background so it never
        // takes part in the layout it measures.
        //
        // IT MUST SIT OUTSIDE THE ZStack, and that is the fix for the second half of
        // the side-view bug (Alex's screenshot of 2026-12-05 23:34 still showed
        // "o things" for "Two things"). The drawer's surface is
        // `Color.black.ignoresSafeArea()`, which expands to the WHOLE SCREEN - so a
        // probe inside the ZStack measured 951 pt of screen while the window was 474,
        // the lid was given 951, and the centred column lost its first 239 pt off the
        // left edge. Measured proof: the column was 474 pt wide in a 474 pt window,
        // where the measure for that width is 370.
        //
        // Outside it, this measures the window the app was actually given - in Split
        // View that is the app's half, not the display.
        .background(GeometryReader { g in
            Color.clear
                .onAppear { window = g.size }
                .onChange(of: g.size) { _, now in window = now }
                .background(barProbe { vertical = $0 })
        })
        .background(Color.black)
        .preferredColorScheme(.dark)
        // The yes/no hangs off the OUTER ZStack, after the black - never off the
        // chat's NavigationStack (see removalAlert), and not as a child inside it
        // (a zero-size Color.clear there made the alert shrink to the top-left).
        .alert(doomedTitle.isEmpty ? "Remove this chat?" : "Remove \u{201C}\(doomedTitle)\u{201D}?",
               isPresented: Binding(get: { doomed != nil },
                                    set: { if !$0 { doomed = nil } })) {
            Button("Remove", role: .destructive) {
                if let id = doomed { doomed = nil; Task { await remove(id) } }
            }
            Button("Cancel", role: .cancel) { doomed = nil }
        } message: {
            Text("It is moved to the deleted folder on the Mac, not destroyed.")
        }
        .onChange(of: request) { _, r in
            guard let r else { return }
            request = nil                    // one tap, one request
            // The panel is SLID, not popped: an overlay inside an `if` is not
            // animated unless the state change itself is animated, and a drawer
            // that appears in one frame reads as a redraw rather than as a panel
            // coming out.
            withAnimation(.snappy(duration: 0.28)) { sidebar = false }
            Task { await carry(r) }
        }
            .task {
                // Keep trying until the Mac answers. iOS asks "find devices on your
                // local network" the first time the app touches 192.168.x.x, and the
                // FIRST request is refused while that prompt is on screen - a single
                // attempt would leave the app sitting on "Not connected" until it was
                // relaunched by hand.
                await reload()
                PushNotifier.shared.start(api: api)
                // LAUNCH ARGUMENT `-jobs`: open straight on the Jobs screen. Only for
                // looking at that screen from the Mac - a simulator tap needs the Mac's
                // own cursor, which a locked screen does not hand out, so without this
                // the Jobs UI could only be judged from the phone by hand.
                if CommandLine.arguments.contains("-jobs") { path = [.jobs] }
                // LAUNCH ARGUMENT `-drawer`: open with the drawer already out, for
                // the same reason as `-jobs` - the panel is a drag or a tap away and
                // neither can be delivered to a simulator from a locked Mac. It is
                // how the drawer's wider geometry on the Duo is measured rather than
                // eyeballed (2026-12-05).
                if CommandLine.arguments.contains("-drawer") { sidebar = true }
                // onChange does not fire for the launch value, so say where we are once.
                PushNotifier.shared.presence(foreground: scene == .active)
                while !api.connected && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    if Task.isCancelled { break }
                    await reload()
                }
            }
            .onAppear { startStream() }
            // Where the app IS, told to the Mac: a turn that ends while the app is
            // in the background pushes a banner (webui.notify_turn_end). Inactive is
            // reported as background on purpose - the phone is not being looked at
            // when it is covered or mid-swipe.
            .onChange(of: scene) { _, now in
                PushNotifier.shared.presence(foreground: now == .active)
            }
            .sheet(item: Binding(get: { fullPicture.map(PicturePath.init) }, set: { fullPicture = $0?.path })) {
                PictureView(path: $0.path, api: api)
            }
            .sheet(isPresented: $info) {
                // The sheet restores through the SAME door the bubble's button uses,
                // so a fork is opened the one way any chat is opened and the sheet
                // needs to know nothing about how a session is loaded.
                ChatInfoView(api: api, onOpen: { _ in }, restoreTo: { idx in await restore(idx) })
            }
    }

    /// Carry out a removal, then follow the Mac: the server answers with the chat
    /// this client is on now, which is NOT the removed one when that was on screen.
    /// `reload()` is what redraws the transcript of wherever it landed.
    ///
    /// A failure leaves the row in place, which is the truth - the chat is still
    /// there. The picker is updated from the reply itself (see BishopAPI.delete),
    /// so the drawer loses the row without waiting for a full refresh.
    private func remove(_ id: String) async {
        let wasOpen = api.session == id
        guard let next = await api.delete(session: id) else {
            events.append(ChatEvent(kind: .info, text: "Could not remove that chat."))
            return
        }
        if wasOpen {
            await open(next)
        } else {
            await api.refresh()
        }
    }

    // MARK: the chat's bar

    /// The chat's top bar, as TOOLBAR CONTENT - not a row of views.
    ///
    /// This used to be a hand-rolled `HStack` handed to `safeAreaBar`. That worked
    /// on every iPhone and could never be right on the iPhone Duo's inner display:
    /// Apple's rule is "the system can only move a bar it owns", so a bar built by
    /// hand keeps its buttons at the top while the system's own bars move to the
    /// side. Alex, holding the Duo: "we should make back and sandwich buttons at top
    /// to be at side as it is for new duo design (maybe for it we have to remove
    /// custom navbar and put standard?)" - and that guess is exactly right.
    ///
    /// Three things are load-bearing:
    ///  * The PLACEMENTS say what each item IS, which is how the system orders a
    ///    vertical bar (primary navigation first, then prominent actions).
    ///    `.cancellationAction` is Apple's slot for a custom back/close button.
    ///  * Each item is a `Label`, i.e. symbol AND title. A vertical bar has a fixed
    ///    width, so the system shows the symbol and drops the text - but it needs
    ///    both to choose, and the title is what VoiceOver reads.
    ///  * `.principal` for the title, but only in a HORIZONTAL bar - see the note on
    ///    the item itself: a vertical bar cannot hold it, and the title moves into
    ///    the transcript (`titleRow`) instead of disappearing.
    ///
    /// `verticalBar` is the one condition all of that hangs on, and it is now the
    /// SYSTEM's own answer rather than a guess from the size class.
    ///
    /// iOS 27's `toolbarVerticalEdge` is non-nil exactly when the current context is
    /// using a vertical bar, so it has no failure mode on another device. A size
    /// CLASS is the wrong instrument here and I shipped it first: an iPad is
    /// regular-width too, but its bar is horizontal, so `.principal` was suppressed
    /// and the title dropped into the transcript on a screen where the bar could hold
    /// it perfectly well. Below iOS 27 (and on this Mac's Xcode 16.2, which has no
    /// such symbol) nothing goes vertical anyway, so "horizontal" is the right answer
    /// there - which is what the fallback says.
    private var verticalBar: Bool { vertical }

    @ToolbarContentBuilder private var chatBar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            // Back: the DRAWER, not a menu - Alex, with the Gemini app on screen:
            // "change the back button on ios works, it show menu, but many is wrong
            // style, it should navigate back to another window. That window should
            // have New chat, settings and list of chats".
            Button { open(true) } label: {
                Label("Chats", systemImage: "line.3.horizontal")
            }
            .accessibilityLabel("Chats, new chat and settings")
        }
        ToolbarItem(placement: .principal) {
            // ONLY IN A HORIZONTAL BAR. In a vertical bar the width is fixed and
            // the item would have to be a symbol, so a title rendered here is simply
            // dropped - measured on Alex's inner-display screenshot (2026-12-05): the
            // strip showed the two buttons and no title at all. With nothing to
            // declare, the item does not exist, and the title appears in the
            // transcript's own header instead (see `titleRow`).
            if !verticalBar {
                Text(title).font(.headline).lineLimit(1)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            // This chat's own settings and facts - its working directories and its
            // restore points (Alex, 2026-12-10: "another button on navigation panel
            // ... on iphone due it will be on right ... settings and info about
            // chat. That is where we can set working directory").
            Button { info = true } label: {
                Label("Chat info", systemImage: "info.circle")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { Task { await newChat() } } label: {
                Label("New chat", systemImage: "square.and.pencil")
            }
        }
    }

    /// Stats strip and composer, in one bar under the transcript. They used to be

    /// True when the build toolchain and the running OS both know Liquid Glass.
    /// The COMPILER gate matters as much as the runtime one: `glassEffect` does
    /// not exist in the iOS 18 SDK, and a missing symbol is a compile error even
    /// inside an `#available` check. Xcode 26.2 and later ship Swift 6.2, so
    /// `compiler(>=6.2)` is exactly "the SDK has the glass APIs"; on Xcode 16 the
    /// whole glass branch is eliminated and never type-checked.
    private var glassBar: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    /// The chat's name, for a pose whose bar cannot hold it.
    ///
    /// In a vertical bar the width is fixed and every item has to be a symbol, so the
    /// system drops a title given to `.principal` - measured on Alex's inner-display
    /// screenshot (2026-12-05): the strip carried both buttons and no title at all.
    /// Rather than lose it, it moves here: the first row of the transcript, at the
    /// leading edge of the reading column, in the same type the bar used.
    ///
    /// It scrolls away with the text on purpose. A title pinned over a long chat is a
    /// caption nobody needs twice, and this is the pose where the column is the point.
    private var titleRow: some View {
        HStack(spacing: 0) {
            Text(title).font(.headline).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 2)
    }

    /// Stats strip and composer, in one bar under the transcript. They used to be
    /// two more rows of the VStack; behind the glass they belong to the bottom
    /// edge effect instead.
    private var bottomBars: some View {
        VStack(spacing: 0) {
            if api.busy { liveBanner }
            if showFollowDebug { followStrip }
            statsStrip
            composer
        }
    }

    /// OFF by default, and KEPT on purpose (Alex: "hide debug panel now, dont
    /// remove it completely"). It is the one place the follow logic can be read
    /// off the screen rather than reasoned about, and it already earned its keep:
    /// the autoscroll bug that survived several commits was found by subtracting
    /// the numbers it prints - cc43951 ct291 off43548 - which is a subtraction no
    /// amount of reading the code had produced. Flip this to true and rebuild when
    /// the transcript misbehaves again; it is a compile-time constant, so a
    /// release build carries none of it.
    private let showFollowDebug = false

    /// How tall the fold's gap may get (see `holdFoldedHeight`). One screen is the
    /// ceiling: a gap taller than that cannot be "the space a fold gave back", it
    /// is dead space to scroll through.
    private var slackCap: CGFloat { UIScreen.main.bounds.height }

    /// What the follow logic thinks, and the four numbers it is made of.
    ///
    /// Left: F `following` (the reader is at the newest text and autoscroll is
    /// armed), B `belowFold` (the newest line is under the bottom edge, so there is
    /// something to fix), D `dragging` (a finger or its momentum owns the scroll),
    /// P `placing` (a just-sent message is flying to the top). Green means armed.
    ///
    /// Right, in device points: cc content height, ct container height, off scroll
    /// offset, vis the bottom of the visible content, ins the bottom content inset
    /// the bars hold open. `below` is `vis < cc + ins` and nothing else, so a wrong
    /// one of these is visible here directly - which is the only reason the real
    /// bug was found.
    private var followStrip: some View {
        HStack(spacing: 6) {
            Text("follow\(following ? "1" : "0") below\(belowFold ? "1" : "0") drag\(dragging ? "1" : "0") place\(placing ? "1" : "0")")
                .font(.system(size: 10, design: .monospaced))
            Spacer()
            Text("cc\(Int(geo.content)) ct\(Int(geo.container)) off\(Int(geo.offset)) vis\(Int(geo.visibleMaxY)) ins\(Int(geo.bottomInset)) sl\(Int(slack))")
                .font(.system(size: 10, design: .monospaced))
        }
        .foregroundStyle(following ? .green : .orange)
        .padding(.horizontal, 6).padding(.bottom, 2)
    }

    /// A turn is in flight somewhere (here, the terminal, or another phone):
    /// its words land at the END of the transcript, so say so at the top.
    private var liveBanner: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini).tint(.gray)
            Text(liveLine).font(.system(size: 11, design: .monospaced)).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 6).padding(.bottom, 4)
        .foregroundStyle(.gray)
    }

    /// The live counter belongs here, not in the stats strip: that one is a
    /// single line of fixed figures, and a moving number made it wrap.
    private var liveLine: String {
        var s = "Bishop is writing now - the answer appears at the bottom"
        if api.liveTokens > 0 {
            s = String(format: "live %dk tok at %.1f tok/s", api.liveTokens / 1000, api.liveRate)
            if api.liveTokens < 1000 { s = String(format: "live %d tok at %.1f tok/s", api.liveTokens, api.liveRate) }
        }
        return s
    }

    private var title: String {
        api.sessions.first { $0.id == api.session }?.title ?? (api.session.isEmpty ? "Bishop" : api.session)
    }

    // MARK: the drawer

    /// What a row of the drawer asked for. A row is INERT: it records the request
    /// and the one task in the body carries it out (and closes the drawer). That
    /// keeps each row one line and, more to the point, keeps the DECIDING in one
    /// place - what an id means (open that chat) is written once, instead of at
    /// every row that can produce one.
    struct MenuRequest: Equatable {
        var screen: Screen?               // push a screen (Settings)
        var newChat = false
        var session: String?              // open this chat (empty id = the unsaved one)
    }

    /// A screen the chat can push. The stack's path is what pushes it: a
    /// `NavigationLink` inside a menu of rows highlights its row and pushes
    /// NOTHING (verified on the simulator, twice), and this cannot silently fail.
    enum Screen: Hashable { case settings, jobs, job(String) }

    /// The drawer: the chats, then the app's own furniture. This is what the
    /// reference app (Gemini) opens from the button at the top left, and it
    /// replaced a `Menu` under a chevron - a MENU is the wrong widget for a LIST
    /// (a dozen chats in a popover hang off the button, in the middle of the
    /// screen, in a panel sized by its own contents).
    ///
    /// It is the BOTTOM layer now, and the chat slides off it (see the body): no
    /// scrim and no `if`, so there is nothing to fade - the reveal is the chat's own
    /// slide, which is also why the panel needs no transition of its own. The panel
    /// is wider than the screen (drawerWidth is capped at 380pt) and anchored to the
    /// left edge, so its right-hand edge is off screen until the chat slides away -
    /// the reveal is of the part that was already there, at the width it will have
    /// when open, which is what stops the rows from re-laying-out mid-gesture.
    ///
    /// A hand-rolled layer, not `toolbar(.principal)` + NavigationSplitView - both
    /// of those were tried first and neither works here. `.principal` centres its
    /// item against the WHOLE bar and ignores what precedes it, so a leading button
    /// simply sat on top of the title (watched on the simulator), and a
    /// NavigationSplitView gives up the glass header and the scroll-into-the-bars
    /// effect entirely.
    @ViewBuilder private var drawer: some View {
        ZStack(alignment: .leading) {
            // The drawer's SURFACE ignores the safe area - its own black has to reach
            // every edge - while the rows stay inside it, which is what keeps the
            // status row off the home indicator AND "Bishop" off the status clock:
            // Alex, on the panel of the sliding lid - "just make bishop label lower".
            // Before this the `ignoresSafeArea` sat on the ZStack, so it moved the
            // CONTENT too and the header slid up under the clock.
            Color.black.ignoresSafeArea()
            panel
                // The panel is placed by its LEFT EDGE at the inset, and its rows
                // stay inside the safe area; the black around them is what reaches
                // the screen's edges and the home indicator. A plain
                // `.frame(width:)` here would CENTRE the panel in the layer instead
                // (a frame places its content in the middle), which is what put the
                // first attempt's rows half behind the chat.
                .frame(width: drawerWidth, alignment: .leading)
        }
    }

    /// The chat's own leading edge, where the drag back to the drawer begins: the
    /// chat stops exactly at the drawer's width, so this is both how far the chat
    /// slides and how wide the strip is that a drag may start in.
    private var edgeZone: CGFloat {
        drawerWidth
    }

    /// Drag the chat right to reveal the drawer, left to put it back.
    ///
    /// The chat is ALREADY at `drawerWidth` when the drawer is open, so the finger's
    /// own translation IS the position: dragging it from there to 0 closes the panel
    /// exactly as a finger expects, with no separate "where did this drag start"
    /// bookkeeping. The drag is only picked up on the chat's leading edge - the strip
    /// the drawer leaves beside it - because a drag anywhere else belongs to the
    /// transcript, which scrolls.
    ///
    /// Three details are load-bearing, all measured: `minimumDistance: 4` low enough
    /// that a slow drag is still a drag (a 44pt edge strip asked against a
    /// whole-screen frame was delivered nothing until the distance threshold was
    /// lowered); the drag PICKED from the zone's outcome rather than claimed
    /// high-priority; and `onEnded` clearing `dragging`, without which the
    /// transcript would never follow the newest text again.
    private var slide: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                guard sidebar || v.startLocation.x <= edgeZone else { return }
                dragging = true
                let x = max(0, min(drawerWidth, (sidebar ? drawerWidth : 0) + v.translation.width))
                let want = x > drawerWidth * 0.3
                if want != sidebar {
                    withAnimation(.snappy(duration: 0.28)) { sidebar = want }
                }
            }
            .onEnded { _ in
                dragging = false
                if sidebar { open(false) }
            }
    }

    /// How far the chat slides - i.e. how much of the screen the drawer takes, and
    /// with it how wide the strip of chat left beside it is. Alex, after the sliding
    /// lid shipped: "make it a bit less opened bu chat, I mean chat goes a bit less
    /// to right" - 0.86 of a 402pt screen is 346, which left a 56pt (14%) strip of
    /// chat, and he wants more of the chat on show. 0.78 is 314, a 88pt (22%) strip:
    /// the classic iOS drawer share.
    ///
    /// NOT shrunk any further than that, on purpose. Alex then, with that build in
    /// his hand: "text at left ends with ... before it reaches chat. I want text to
    /// go bellow chat". His screenshot measures it exactly: a title's "..." sat at
    /// 274pt while the chat's edge stands at 302pt. The first attempt at this took
    /// 12pt off the PANEL - which is the wrong lever: it drags the row's highlight and
    /// the status row's divider out from under the chat, and it leaves the text where
    /// it was, so the dead space survives and the panel just looks narrower (which is
    /// what Alex saw: "it seems same for me"). What the text needs is the space the
    /// row was wasting, not a narrower panel - see drawerRow.
    ///
    /// Not a constant, because in landscape 0.86 of the width is very nearly the
    /// whole screen for a single column of rows.
    ///
    /// 420 rather than 380 since the Duo's inner display arrived: 380 is 57% of
    /// 669 pt, which reads as a stubby panel with the chat barely moved, while on
    /// every phone the 0.78 share is far under the cap and decides instead.
    private var drawerWidth: CGFloat {
        // The WINDOW again (see `window`). This is the second half of the dead field
        // on the Duo's inner display: a drawer sized from the OUTER screen's width
        // takes 420 of the inner display's 951 pt with the chat slid open, and it is
        // that many points the chat is pushed off the right edge. Measured on Alex's
        // own screenshot at 375 pt before this change, against a 669 pt inner width.
        // Until the first measurement arrives (`window` is zero for one pass) the
        // screen is the fallback, so the panel is never a zero-width flash.
        min((window.width > 0 ? window.width : UIScreen.main.bounds.width) * 0.78, 420)
    }

    /// Show or hide the drawer, as an ANIMATION, with the CHAT moving - the panel is
    /// under it and has nothing to animate of its own. This is the one place the
    /// animation is chosen, so a row that closes the panel animates like the button.
    private func open(_ want: Bool) {
        withAnimation(.snappy(duration: 0.28)) { sidebar = want }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Bishop").font(.title3.weight(.semibold))
                Spacer()
                drawerRow("Close", "xmark", action: { open(false) })
            }
            .padding(.leading, 23).padding(.trailing, 7)
            .padding(.top, 14).padding(.bottom, 10)

            drawerRow("New chat", "square.and.pencil",
                      action: { request = MenuRequest(newChat: true) }, selected: true)
            drawerRow("Settings", "gearshape", action: { request = MenuRequest(screen: .settings) })
            // What the Mac is doing on its own. Next to Settings because it is the
            // app's own furniture rather than a chat: a job and its runs are not a
            // conversation the reader is having (see JobsView).
            drawerRow("Jobs", "clock.arrow.circlepath", action: { request = MenuRequest(screen: .jobs) })

            // The chat list is the part that scrolls: a hundred conversations must
            // not push the rows above off the top of the panel. It has to be told to be
            // RIGID, or it sizes itself to its own tallest child and a long title drags
            // the whole panel wider than the chat that is supposed to cover it.
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    drawerCaption("Chats")
                    // The UNSAVED chat comes first when there is one on screen. The
                    // app shows a chat the server has not written down yet (or an
                    // empty new one), and a list that omitted it would read as "my
                    // conversation is gone" while it is right there behind the
                    // panel. Alex's ask is a list of chats, and the one being read
                    // is one of them.
                    if api.session.isEmpty {
                        drawerChat(id: "", title: events.isEmpty ? "New chat" : "This chat", selected: true)
                    }
                    ForEach(api.sessions) { s in
                        drawerChat(id: s.id, title: s.title, subtitle: s.subtitle,
                                   selected: s.id == api.session)
                    }
                    if api.sessions.isEmpty && !api.session.isEmpty {
                        Text("Nothing saved yet").font(.footnote).foregroundStyle(.secondary)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)

            // The one row that talks about the Mac instead of the app's own
            // screens, and the reason it is here: the drawer is what a reader opens
            // when the app seems dead, so the state has to be readable without
            // going anywhere. The address is on the Settings screen above it.
            HStack(spacing: 8) {
                Circle().fill(api.connected ? Color.green : Color.orange).frame(width: 8, height: 8)
                Text(api.connected ? "Connected" : "Not connected").font(.footnote)
                Spacer()
                Text(api.host).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 10)
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.12)).frame(height: 1) }
        }
        // The panel is CUT at the drawer's own edge - a real cut, not a frame: a
        // `.frame(width:)` on the vivid rows would not stop a rigid child from drawing
        // at its full width, and a long title would then run on UNDER the chat as a
        // column of clipped glyphs down the whole screen. This way a title runs on
        // until the chat's lid, at the width the lid comes to rest at, and is cleanly
        // gone past it.
        .frame(width: drawerWidth, alignment: .leading)
        .clipped()
    }

    /// One row of the drawer. Every row of the panel is one of these - the two
    /// fixed ones and every chat - so the hit area, the highlight and the leading
    /// margin are written once. A chat has no symbol: an icon on every line of a
    /// list of conversations is wallpaper, while "New chat" and "Settings" need
    /// one to be told apart at a glance.
    ///
    /// `subtitle` is the chat's old label (date + opening words) under its NAME,
    /// smaller and dimmer: the name says what the chat was about, the subtitle
    /// still says which one it was. The fixed rows pass none, so they keep one line.
    private func drawerRow(_ title: String, _ symbol: String, subtitle: String = "",
                           action: @escaping () -> Void,
                           selected: Bool = false) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if !symbol.isEmpty { Image(systemName: symbol).font(.system(size: 16)).frame(width: 22) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16)).lineLimit(1)
                        // NOT truncated at the panel's edge: the drawer is the layer UNDER
                        // the chat, so a long title runs on until the chat covers it. Alex,
                        // with the truncating build in his hand: "text at left ends with
                        // ... before it reaches chat. I want text to go bellow chat" - his
                        // screenshot put the "..." at 274pt while the chat's edge is at
                        // 302pt, i.e. ~30pt of black between the two, spent on a "..." the
                        // reader did not need. The panel clips this at its own edge (see
                        // `panel`), which IS where the chat's lid comes to rest.
                        .fixedSize(horizontal: true, vertical: false)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 12))
                            .foregroundStyle(.secondary).lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .background(selected ? Color.white.opacity(0.12) : .clear)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    /// One chat in the list: the same row, named by the chat it opens and captioned
    /// by the date + opening words it used to be named by.
    ///
    /// A LONG PRESS offers to remove it (Alex: "I likes how you had press and hold
    /// before and a menu showed up, we can add more things into that manu later").
    /// The contextMenu is attached to the ROW and the row is a Button, so the menu
    /// waits for the long press and the tap still opens the chat - the two do not
    /// fight, which is the whole reason this is the right instrument rather than a
    /// swipe or an edit mode.
    ///
    /// The UNSAVED chat (id "") has no files on the Mac, so it gets no menu: there
    /// is nothing to move, and an item that silently does nothing is worse than a
    /// menu that is not there.
    @ViewBuilder
    private func drawerChat(id: String, title: String, subtitle: String = "", selected: Bool) -> some View {
        let row = drawerRow(title, "", subtitle: subtitle,
                            action: { request = MenuRequest(session: id) }, selected: selected)
        if id.isEmpty {
            row
        } else {
            row.contextMenu {
                Button(role: .destructive) { askDelete(id, title) } label: {
                    Label("Remove chat", systemImage: "trash")
                }
            }
        }
    }

    /// The menu asks first: removing IS reversible (the Mac moves the chat to
    /// logs/deleted/), but not from inside this app, so a mis-tap would cost a trip
    /// to the Mac. The words say what really happens, so "remove" is not read as
    /// "the conversation is destroyed".
    ///
    /// The chat's NAME goes into the alert with it, and that is not decoration: on
    /// 2026-10-24 three of Alex's real conversations were moved by mis-aimed taps,
    /// and the alert that asked "Remove this chat?" said nothing about which one,
    /// so there was no way to notice before answering yes.
    private func askDelete(_ id: String, _ title: String) {
        doomedTitle = title
        doomed = id
    }

    private func drawerCaption(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
    }

    // MARK: transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if verticalBar { titleRow }
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(events) { e in
                        EventRow(event: e, api: api, fullPicture: $fullPicture,
                                 onOpenSession: { request = MenuRequest(session: $0) },
                                 onRestore: restore)
                            .id(e.id)
                    }
                    if !api.connected {
                        // The connect form is NOT here any more: a card in the
                        // transcript is in the path of the answer and, worse, it
                        // was the app's only way into the address - unreachable
                        // the moment a stale address stopped answering. It lives
                        // in Settings (menu > Settings) as of 2026-10-15; this is
                        // a signpost to it, and it draws NOTHING while the app is
                        // connected.
                        NotConnectedRow(api: api)
                    }
                }
                // No horizontal padding: the transcript runs edge to edge
                // (Alex's ask), because the rows that need a margin carry it
                // themselves - both SPEAKERS are inset on their own side, 14pt
                // each, so a bubble reads as the user's and an answer as
                // Bishop's, while a tool chip, a diff and the thought's grey
                // rule (drawn AT the left edge, the one place an inset shows as
                // a stripe of nothing) keep the full width.
                .padding(.horizontal, 0).padding(.top, 8)
                // No cap and no centring frame: the transcript fills whatever the
                // scroll view offers. There WAS a cap here (see availableWidth) and it
                // is what put padding on the outer display and in Split View, because
                // a capped column laid out in a wider box is centred - which reads as
                // a margin on both sides.
                .frame(maxWidth: .infinity, alignment: .leading)
                // The ROWS alone are measured, and the fold's gap sits BELOW the
                // measurement. Inside the stack it was part of its own input -
                // grow the gap, the height grows, the reading changes - and the
                // log showed it ringing: cc alternating +-46 for as long as the
                // screen was left alone.
                .background(GeometryReader { g in
                    Color.clear.onChange(of: g.size.height) { _, h in
                        holdFoldedHeight(h, proxy)
                    }
                })
                Color.clear.frame(height: slack)
                Color.clear.frame(height: 1).id("bottom")
            }
            .background(GeometryReader { g in
                Color.clear.onChange(of: g.size.height) { _, h in viewport = h }
            })
            .scrollDismissesKeyboard(.interactively)
            // Where the newest text is: below the fold, or already on screen?
            // Only this decides whether a scroll would be a scroll DOWN.
            .modifier(TranscriptScroll { g in
                // FOLLOWING is "the reader is at the newest text", and the
                // transcript being at its bottom IS that fact - so it is settled
                // here, on every geometry change, and not only when a gesture
                // ends. Nothing else ever turned it back on: Alex's report is
                // that autoscroll works until he touches the transcript once and
                // never returns after that. A finger on the glass is the one
                // exception - mid-drag the reader is still deciding - and a
                // scroll this view makes itself only ever brings the bottom UP,
                // to a place that was already on screen, so it cannot re-arm
                // anything by accident.
                geo = g                                  // the debug strip's numbers
                let below = g.below
                // TWO RULES, and between them they are the whole thing - Alex
                // named one each:
                //
                //   at the bottom            -> follow, always
                //   away from it under a hand -> do not
                //
                // "at the bottom" wins outright, so arriving there re-arms at once
                // even mid-flick ("it should reactivate green as soon as it reaches
                // bottom or more"), and a drag that starts at the bottom is not
                // thrown off by its own first frame. Being away from the bottom
                // only stops the follow while a finger OWNS the scroll - otherwise
                // a newline growing the composer, which pushes the bottom down for
                // the moment before the scroll catches up, would switch the follow
                // off by itself ("it is in green but once there is new line in
                // input field it goes orange again").
                //
                // This replaced `following = !below`, which turned the follow off
                // whenever the transcript was not at the exact bottom - so the
                // composer's growth and every ordinary frame of a drag could stop
                // it, and nothing but a send could start it again.
                if !below { following = true }
                else if dragging { following = false }
                belowFold = below
                // ...and having arrived at the bottom, WAKE the follow. Geometry
                // reports a new position from its own callback, where SwiftUI
                // writes no view state into the layout pass, so no onChange sees
                // the swing this change makes to `belowFold`: without this call a
                // reader who scrolls back down while text streams sits on hidden
                // text until the next token. Not mid-drag - that is the reader
                // still deciding - on arrival at the very bottom `dragging` has
                // already cleared whatever the gesture did.
                if !below, !dragging { follow(proxy) }
            } onPhase: { touching in
                // ONLY a finger, or the momentum it left behind, blocks following.
                // Not "not idle": this view's own scrolls report `.animating`, and
                // treating that as the reader meant that while text was arriving -
                // and the animation was being retargeted over and over - dragging
                // stayed true almost permanently and follow() returned early every
                // single time. That was "autoscroll does not work at all".
                dragging = touching
                // The hand is what stops the follow, and it stops it the moment the
                // drag is set rather than at the settle ("make it to disable follow
                // mode as soon as drag is set"). The geometry callback above applies
                // the other half - being AT the bottom re-arms, mid-gesture
                // included - so this only ever has to switch it off, and only while
                // the finger really owns the scroll.
                if touching { following = false }
                // ...and reaching the bottom brings it straight back, even if the
                // gesture is still in flight (a flick's momentum IS the reader
                // arriving). This is the other half of Alex's report: "it should
                // reactivate green as soon as it reaches bottom or more" - waiting
                // for the settle meant the strip only turned green once everything
                // had come to rest, and a gesture that ended a hair short of the
                // bottom left it orange for good. Arriving is a fact, so it is
                // decided by the fact, not by the gesture's end.
                if !belowFold { following = true }
            })
            // What needs following, and the ORDER here is the whole trick: it is
            // the newest text ending up BELOW THE FOLD that is watched, not the
            // text arriving. On the text change alone the geometry still says
            // "the bottom is on screen" - it is the layout that follows that
            // pushes it down - so a text-driven scroll sees nothing to do, does
            // nothing, and the transcript freezes with the new line hidden. The
            // geometry change is the moment there is really something to fix. It
            // is also, by construction, only ever a DOWNWARD fix: a block that
            // shrinks (a thought rewritten as a shorter paragraph) moves the
            // bottom UP, belowFold goes false, and nothing is scrolled at all -
            // which is exactly the stillness Alex asked for.
            .onChange(of: belowFold) { _, _ in follow(proxy) }
            .onChange(of: events.count) { _, _ in follow(proxy) }
            .onChange(of: events.last?.text) { _, _ in follow(proxy) }
            // The keyboard is the third reason the newest line can end up hidden,
            // and the one that was reported: the composer takes the room the live
            // thinking block was using, so the block slides under the fold with no
            // text having changed.
            .onChange(of: viewport) { _, _ in follow(proxy) }
            // The turn is over: nothing more is coming to eat the fold's reserve,
            // so it is handed back rather than left as a hole below the answer.
            .onChange(of: api.busy) { _, busy in if !busy { releaseSlack(proxy) } }
        }
    }

    /// Bring the newest text back into view - DOWNWARDS ONLY, and only while the
    /// reader is at the newest text. Both halves are load-bearing:
    ///
    /// `following` is off the moment the reader scrolls away from the newest line
    /// (see TranscriptScroll, which listens to the scroll phase), so a turn in
    /// flight cannot drag them back to the bottom, and it comes back on when they
    /// return there.
    ///
    /// The `below` test is what makes this direction-only. Reaching for the
    /// bottom would also "fix" the case where the newest line is ABOVE the fold,
    /// which is what a shrinking block does - and pulling the chat up there is
    /// exactly the jump Alex rejected automatic binding for. If the bottom is
    /// already on screen there is nothing to do, so the block simply keeps its
    /// held height and the chat sits perfectly still.
    private func follow(_ proxy: ScrollViewProxy) {
        // A send is the one scroll wanted for its own sake: the user's message
        // goes to the TOP so the answer has the screen below it.
        if let id = mine {
            mine = nil
            following = true            // ...and then the answer is to be followed
            // `placing` until the jump has landed, or the geometry it produces -
            // the message at the top, everything else below the fold - would read
            // as "the newest line is hidden" and be undone on the next line.
            placing = true
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(id, anchor: .top)
            } completion: {
                placing = false
                // The jump is done, so the ordinary rule applies again - and it
                // has to be run here, because the send itself is not a trigger:
                // until the first token arrives nothing else would pull a
                // too-long transcript down to the newest line.
                DispatchQueue.main.async { follow(proxy) }
            }
            return
        }
        guard following, !dragging, !placing else { return }
        // One turn later, because these values come from layout and this runs
        // inside the change that produced them: on a text change they still
        // describe the frame BEFORE that text was laid out. Measured: a stale
        // content height read 1477 where the true one was 1290.
        DispatchQueue.main.async {
            guard following, !dragging, !placing else { return }
            // Also the direction test, and it reads the way it is written:
            // belowFold true MEANS the newest line is under the bottom edge, so
            // that is the case to fix. (Written the other way round once, as
            // `guard !belowFold`, which scrolled only when there was nothing to
            // scroll to and so never followed anything at all.)
            if canMeasure { guard belowFold else { return } }
            else { guard content > viewport + 1 else { return } }
            // A short LINEAR animation, not none and not a spring: text arrives
            // continuously, so this is retargeted before it finishes and the
            // result is a steady glide. A snap reads as a jump (Alex: "it just
            // jumps to new line without animation") and a spring overshoots and
            // fights the next one.
            withAnimation(.linear(duration: 0.12)) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    /// A row that FOLDS (a thought at the end of its turn, a run_shell box once its
    /// result lands) hands back every point of height it was using, and the
    /// transcript is pinned to its END - so losing height slides the whole
    /// conversation down, which reads as "it scrolled the wrong way". Alex, who
    /// named the rule: "if it allocated space, it should not remove it from scroll
    /// height".
    ///
    /// Hence ONE transparent gap, `slack`, laid out BELOW the rows and above the
    /// bottom sentinel. Height the rows give back is added to it, height they take
    /// is subtracted from it (floored at 0, so the gap is eaten first and new text
    /// appears where the gap was). Content height is therefore unchanged across a
    /// fold and the rows above keep their exact position.
    ///
    /// IT IS A GAP, NOT A RATCHET (2026-10-31). The reserve exists to hold the
    /// conversation still until the text that will eat it arrives, so it is
    /// BOUNDED and it ENDS:
    ///
    ///  * `slackCap` - one screen. A gap taller than a screen cannot be "the space
    ///    a fold gave back", it is dead space the reader has to scroll through.
    ///  * a fold AFTER the turn is over reserves nothing: no text is coming to
    ///    spend it. That was Alex's second report of the same evening - "chat
    ///    extended by x3 and scrolled to very bottom showing empty black" -
    ///    measured on the simulator: 282pt reserved at the instant a turn ended,
    ///    and the transcript clamped down by it, leaving the hole in his
    ///    screenshot.
    ///  * while the reader is away from the bottom the gap drains, because nothing
    ///    down there is being read.
    ///  * `releaseSlack` clears whatever is left when the turn ends.
    ///
    /// It is geometry, not a scroll rule, so it holds for every row that folds,
    /// including ones written later. `h` is the ROWS only - the gap is laid out
    /// below their measured view, not inside it. Inside the stack it was part of
    /// its own input (grow the gap, the height grows, the reading changes) and the
    /// log showed the ring: cc alternating +-46 for as long as the screen was left
    /// alone.
    private func holdFoldedHeight(_ h: CGFloat, _ proxy: ScrollViewProxy) {
        let step = h - rowsSeen
        rowsSeen = h
        content = h + slack                 // the debug strip and the fallback want all of it
        guard abs(step) > 0.5 else { return }
        // A shrink keeps its height, up to one screen - but ONLY while a turn is
        // still running. The gap exists to hold the conversation still until the
        // text that will eat it arrives; a fold that happens once the turn is
        // over (the last thought folding as the answer closes it) has no such text
        // behind it, and reserving for it is what left the empty black Alex
        // photographed: measured on the simulator, 282pt reserved at the instant
        // the turn ended, and nothing ever came to spend it.
        if step < 0 { slack = api.busy ? min(slack - step, slackCap) : 0 }
        else { slack = max(slack - step, 0) }
        // ...and it is not kept at all when the reader is AWAY from the bottom:
        // nothing below their viewport is being watched, and the content above it
        // does not move when this does. That is the whole reserve spent, in one
        // step rather than a drip - a drip has to survive many measurements to get
        // anywhere, and there is nothing here for it to gain.
        if !following { slack = 0 }
        // Growing the gap is HALF the job and, on its own, does nothing: the fold
        // has already been laid out, and while the content was short the scroll
        // view clamped its offset down to the new (shorter) bottom. Every point of
        // that clamp is the jump - measured, 140pt on the thought fold. Putting
        // the height back and then re-pinning to the bottom restores the offset
        // that clamp spent, so the rows above do not move at all.
        guard step < 0, following else { return }
        DispatchQueue.main.async {
            guard following, !dragging, !placing else { return }
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    /// Give the fold's reserve back, now that nothing is arriving. A turn has
    /// ended: no new text is going to eat the gap, so it would stand as empty
    /// space below the last line until the next turn's first token - which is
    /// exactly the black Alex photographed on 2026-10-31. Removing it here is
    /// safe IN THE SENSE THAT MATTERS: no fold is about to happen, so nothing
    /// needs the height, and the clamp the removal causes is a scroll down of the
    /// few points the gap still holds - not the multi-screen hole it was.
    ///
    /// Not when the reader is away from the bottom: they are not looking at the
    /// end of the transcript, and pulling its offset would be a jump in a place
    /// they did choose to be.
    private func releaseSlack(_ proxy: ScrollViewProxy) {
        guard slack > 0, following, !dragging, !placing else { return }
        slack = 0
        DispatchQueue.main.async {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    /// Does the OS report the transcript's scroll geometry - and therefore let
    /// the follow be direction-aware? See TranscriptScroll. Without it (iOS 17,
    /// or a build that cannot see the API) the blunter height test stands in,
    /// which cannot tell "below the fold" from "above it".
    private var canMeasure: Bool {
        #if compiler(>=6.0)
        if #available(iOS 18.0, *) { return true }
        #endif
        return false
    }

    // MARK: counters (one dim line, tap for the report)

    /// Two lines, the last turn and the whole session, unlabelled in the same
    /// `in / c / bill / out / cost` shape - Alex's wording: "Don't write 'last'
    /// and 'session'. 'cache' change to 'c'". They are told apart by weight
    /// instead: the SESSION line is the brighter one - Alex asked for the swap
    /// ("Swap colors of current turn statistics line and current session
    /// statistics"), so the running total now carries full contrast and the last
    /// turn, read as a detail of it, sits dimmed below. `in` is the PROMPT at its
    /// true size (bill + c), which is also the context in play for the last turn;
    /// `bill` is the only part that costs money. Calls and the lifetime total
    /// live in the fold.
    ///
    /// The pair used to be `in 75k cache 1.56m`, which Alex rightly reported as
    /// impossible ("How can it be that cache is 1.56m?"): `in` was the BILLED
    /// prompt, `cache` the cumulative gross, two bases on one line. Now in =
    /// bill + c on screen, so the line can be added up by eye.
    private var statsStrip: some View {
        Button { withAnimation { showStats.toggle() } } label: {
            VStack(alignment: .leading, spacing: 2) {
                if let u = api.usage {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(counters(u.lastInput, u.lastCached, u.lastBilled, u.lastOutput, u.lastCost))
                                .foregroundStyle(.gray.opacity(0.55))
                            Text(counters(u.grossInput, u.cached, u.billedInput, u.output, u.sessionCost))
                        }
                        Spacer()
                        Image(systemName: showStats ? "chevron.up" : "chevron.right").font(.caption2)
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    if showStats {
                        Text("calls \(u.calls)   lifetime \(u.totalCost)")
                            .foregroundStyle(.gray.opacity(0.75))
                    }
                } else {
                    // No Spacer here: this row is inside a bar whose parent lets
                    // it grow, and a Spacer made it expand to fill the screen -
                    // "no call yet" floated in the middle of an empty chat. The
                    // chevron branch above wants a Spacer (it pushes the chevron
                    // right), this one has nothing to push.
                    Text("no call yet").bold()
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.gray)
            // A leading frame, because the bar's stack centres what it gets: the
            // figures read as a left-hand margin (Alex's layout), and without
            // this the two-line report floats to the middle of the screen.
            // Full width now - the transcript it sits over is not capped any more,
            // so a centred block would no longer line up with it.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.bottom, 4)
        }
        .buttonStyle(.plain)
    }

    /// One stats line: in = bill + c, so the reader can check the split by eye.
    private func counters(_ prompt: Int, _ cached: Int, _ billed: Int, _ out: Int, _ cost: String) -> String {
        "in \(short(prompt)) c \(short(cached)) bill \(short(billed)) out \(short(out)) \(cost)"
    }

    private func short(_ v: Int) -> String {
        if v < 1000 { return "\(v)" }
        if v < 1_000_000 { return String(format: "%.1fk", Double(v) / 1000) }
        return String(format: "%.2fM", Double(v) / 1_000_000)
    }

    // MARK: reasoning effort (the chip in the composer's option row)

    /// How hard Bishop thinks before answering - the same POST /api/effort the
    /// page's <select> calls. The row it used to be (a segmented picker one line
    /// above the composer) is gone: Alex wants the composer laid out like the
    /// reference - text field on top, and a row of options UNDER it between the
    /// + and the send arrow, with this as the first option. Hence a chip the
    /// width of its own word, in a popover rather than a full-width control.
    ///
    /// Hidden until /api/state has sent the levels: a chip with no level would
    /// either be empty or a guess.
    private var effortChip: some View {
        Group {
            if !api.levels.isEmpty {
                Button { showLevels = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "brain").font(.system(size: 12, weight: .semibold))
                        Text(api.effort).font(.system(size: 13, design: .monospaced))
                    }
                    .foregroundStyle(glassBar ? .white : .primary)
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(glassBar ? AnyShapeStyle(.clear) : AnyShapeStyle(Color(white: 0.2)))
                    .clipShape(.capsule)
                }
                .popover(isPresented: $showLevels) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(api.levels, id: \.self) { level in
                            Button {
                                showLevels = false
                                Task { await api.setEffort(level) }
                            } label: {
                                HStack {
                                    Text(level).font(.system(size: 14, design: .monospaced))
                                    Spacer(minLength: 24)
                                    // The tick marks the level in force; without
                                    // it the list reads as commands rather than
                                    // as a state.
                                    if level == api.effort { Image(systemName: "checkmark") }
                                }
                                .padding(.vertical, 9).padding(.horizontal, 14)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                    .presentationCompactAdaptation(.popover)
                }
                // The level is read when a turn starts, so changing it mid-turn
                // would do nothing anyway.
                .disabled(api.busy)
            }
        }
    }

    // MARK: composer

    private var composer: some View {
        VStack(spacing: 6) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments, id: \.path) { a in
                            AsyncImage(url: api.imageURL(a.path)) { $0.resizable().scaledToFill() }
                                placeholder: { Color.gray }
                                .frame(height: 54).frame(width: 54).clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(alignment: .topTrailing) {
                                    Button { attachments.removeAll { $0.path == a.path } } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .gray)
                                    }.padding(2)
                                }
                        }
                    }.padding(.horizontal, 4)
                }
            }
            // The composer is one glass pill: the text field takes the top, and
            // a row of controls sits under it - + on the left, the options in
            // the middle, the send arrow on the right. That is the reference
            // layout (Alex: "when I type it types above plus and send button,
            // and between plus and send we will have more options"): the field
            // gets the full width and grows upward, while the controls keep one
            // row each, instead of the field being squeezed between the two
            // circles and the + riding up with it as the text wrapped.
            VStack(spacing: 4) {
                TextField("Message Bishop", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.plain)
                    .padding(.vertical, 8)
                    .font(.system(size: 16, design: .monospaced))   // 16pt: iOS never zoom-scales
                    .focused($typing)
                    // No submitLabel/onSubmit on purpose: the Return key must
                    // insert a newline (multiline field, `axis: .vertical`),
                    // and the round arrow on the right is what sends.
                HStack(spacing: 8) {
                    PhotosPicker(selection: $picker, maxSelectionCount: 4, matching: .images) {
                        Image(systemName: "plus").font(.system(size: 18, weight: .semibold))
                            .frame(width: 34, height: 34)
                            .foregroundStyle(glassBar ? .white : .primary)
                            .background(glassBar ? AnyShapeStyle(.clear) : AnyShapeStyle(Color(white: 0.2)))
                            .clipShape(.circle)
                    }
                    effortChip
                    Spacer(minLength: 4)
                    Button { api.busy ? stop() : send() } label: {
                        // One button, two jobs: a turn in flight turns it into the
                        // stop square, and pressing it ends the turn (the stream's
                        // 'end' then clears busy). While idle it is the send arrow.
                        Image(systemName: api.busy ? "stop.fill" : "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .frame(width: 34, height: 34)
                            .foregroundStyle(glassBar ? AnyShapeStyle(.white) : AnyShapeStyle(.black))
                            .background(glassBar ? AnyShapeStyle(.clear) : AnyShapeStyle(.white))
                            .clipShape(.circle)
                    }
                    .disabled(!api.busy && draft.trimmingCharacters(in: .whitespaces).isEmpty && attachments.isEmpty)
                }
            }
            .padding(8)
            // The reference bar is near-black (RGB 2,2,2) while the plain
            // material over this black page reads grey (18,18,18), so the
            // composer asks for a black tint - the one lever that darkens
            // liquid glass without painting over it.
            .glassBar(glassBar, radius: 26, fallback: Color(white: 0.11), tint: .black)
            // Full width, like the transcript above it - the cap that used to be here
            // is gone with `readingWidth` (see availableWidth for why it had to go).
            .frame(maxWidth: .infinity)
            // 4, not 10: the pill now stretches nearly the whole width, which is
            // the room that went to waste beside it. Two points are kept so the
            // glass's rounded edge and the screen's edge do not read as one line.
            .padding(.horizontal, 4)
        }
        .padding(.bottom, 6)
        .onChange(of: picker) { _, items in Task { await addPhotos(items); picker = [] } }
        // Return key inserts a newline - the field is multiline and there is no
        // submitLabel/onSubmit on it - so the round arrow button is the only way
        // to send. Pasted multi-line text therefore survives intact.
    }

    // MARK: actions

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let paths = attachments.map(\.path)
        guard !text.isEmpty || !paths.isEmpty else { return }
        draft = ""
        attachments = []
        dropKeyboard()          // the keyboard goes down and gives the answer the screen
        // The stream replays the turn, but the user's own line is not echoed
        // back mid-turn, so show it at once - same shape as the web page.
        let echo = paths.isEmpty ? text : text + (text.isEmpty ? "" : "\n") + "[picture]"
        let sent = ChatEvent(kind: .user, text: echo, imagePath: paths.first ?? "")
        events.append(sent)
        mine = sent.id          // ...at the TOP, so the transcript fills what is left
        for p in paths { events.append(ChatEvent(kind: .image, imagePath: p)) }
        Task {
            if let problem = await api.send(text: text, paths: paths) {
                events.append(ChatEvent(kind: .info, text: problem))
            }
        }
    }

    /// Take the keyboard down when a message goes out.
    ///
    /// NOT just `typing = false`, which is what this used to be: the composer
    /// hangs off the scroll view in a `safeAreaBar` (see BarsOverTranscript), and
    /// on iOS 26 a focused field inside a BAR does not honour a FocusState change
    /// - the keyboard simply stays up. Apple's forum has it as its own thread
    /// ("@FocusState Doesn't Work" in a toolbar, 797948): the same TextField moved
    /// out of the bar unfocuses normally, so the bug is the bar, not the binding.
    ///
    /// That is why this worked once and then stopped: nothing in `send()` changed,
    /// the composer's HOME did. On the iOS 18 SDK the app takes the legacy VStack
    /// branch (no safeAreaBar) and `typing = false` alone still dismisses - which
    /// is exactly why the local simulator build cannot reproduce Alex's report and
    /// the iOS 26 build can.
    ///
    /// resignFirstResponder goes through UIKit, below the focus engine, so it is
    /// not subject to the bar's bug. Both are called: FocusState still clears
    /// SwiftUI's own focus state to false, so the field is not left believing it
    /// is focused when it is not - it just cannot be the only lever.
    private func dropKeyboard() {
        typing = false
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
        #endif
    }

    private func stop() {
        // No local busy=false: the Mac ends the turn and the stream reports it,
        // so the button cannot flip back to "send" while the answer still runs.
        Task { await api.stopTurn() }
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let path = await api.upload(data) {
                attachments.append((path, "photo"))
            }
        }
    }

    private func newChat() async {
        await api.newChat()
        events = []
        events = [ChatEvent(kind: .info, text: "New conversation.")]
        slack = 0                           // a replaced transcript holds nothing
        rowsSeen = 0
    }

    /// Do ONE thing a drawer row asked for. The request is cleared before the work
    /// starts (in the body's onChange), so a second tap is a second run rather than
    /// a repeat of the first. An empty session id is the unsaved chat already on
    /// screen - there is nothing to load for it, only an empty transcript.
    private func carry(_ r: MenuRequest) async {
        if let s = r.screen { path.append(s) }
        if r.newChat { await newChat() }
        if let id = r.session {
            if id.isEmpty { await newChat() } else { await open(id) }
        }
    }

    private func open(_ id: String) async {
        await api.load(session: id)
        await reload()
    }

    /// Restore this chat to the point before message `idx`, and show where it landed.
    ///
    /// The Mac FORKS the conversation (a new session) and puts the tracked files
    /// back, so what comes out is a session id - which is opened by the same route a
    /// chat in the drawer is, not by anything special. A failure is spoken in the
    /// transcript rather than in an alert: this is one of the places where what
    /// happened to the FILES matters as much as what happened to the chat, and the
    /// Mac's own line ("gemini-chat: 3 written, 1 removed") is the honest report.
    private func restore(_ idx: Int) async {
        let (forked, error) = await api.restoreCheckpoint(idx: idx)
        if let error {
            events.append(ChatEvent(kind: .error, text: "Could not restore: " + error))
            return
        }
        if let forked { await open(forked) }
    }

    private func reload() async {
        if !api.connected { await api.connect() }
        if let (list, sess) = try? await api.events(session: nil) {
            events = list
            slack = 0                    // a DIFFERENT transcript: hold nothing from
            rowsSeen = 0                 // the one before it (and growth floors at 0)
            api.session = sess
            await api.refresh()          // counters, session list, effort
        }
    }

    /// The stream replays the turn in flight, so a reconnecting phone rebuilds
    /// only the live part. The Mac does the grouping (reasoning tokens into one
    /// thought, content into one answer, a tool call starting a new phase), and
    /// each batch is MERGED onto the rows already on screen - so what arrives
    /// joins the bubble it belongs to instead of opening a new one.
    ///
    /// The server does NOT say that a replay is a replay: it rebuilds the turn in
    /// flight from its 'start' event and sends it to every client identically, so
    /// a client that just connected sees a thought already in progress. `live`
    /// (which carries nothing but counters) is the one signal reserved for a turn
    /// actually running, and the server emits the first one 0.15 s after the
    /// first reasoning token - so its arrival is when the thought on screen can
    /// honestly start being timed.
    private func startStream() {
        api.startStream(onEvents: { batch in
            for row in batch { merge(row) }
        }, onLive: { markWatched() }, onStart: {
            api.busy = true
            api.liveTokens = 0
        }, onEnd: {
            api.busy = false
            closePhase(everything: true)   // a turn can end mid-thought, mid-answer
        })
    }

    /// A recall goes in FRONT of the turn it belongs to, not at the bottom of the
    /// transcript. A phase continues only while it is the LAST row - that is how
    /// a streamed thought or answer grows - so appending a recall in the middle
    /// of one would slice the thought in two, and a step that happened to open
    /// with reasoning would leave that half stranded below the new row.
    ///
    /// The turn is the run of OPEN rows at the end: live, that is the thought or
    /// the answer being written. In a replay every row of a finished hop is
    /// closed, so the recall lands after them - which is where it belongs anyway,
    /// with the rest of that hop.
    private func insertRecall(_ row: ChatEvent) {
        var at = events.count
        while at > 0 && events[at - 1].open { at -= 1 }
        events.insert(row, at: at)
    }

    /// One batch of streamed rows onto the transcript. A thought or an answer
    /// continues the last row of its kind if that is what it is; a tool call
    /// closes the open thought first, exactly like grow()/endThought() do in the
    /// browser. Tool arguments are re-sent with every delta, so the last one wins
    /// rather than being appended - otherwise every token doubles the line.
    private func merge(_ row: ChatEvent) {
        switch row.kind {
        case .answer where row.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            return                                   // invisible, as the page hides it
        case .thought, .answer:
            if let last = events.last, last.kind == row.kind, last.open {
                events[events.count - 1].text += row.text
                return
            }
            closePhase()                             // a new thought folds the old one
            var fresh = row
            fresh.open = true
            events.append(fresh)
        case .recall:
            insertRecall(row)
        case .tool:
            closePhase()
            // Arguments are re-sent as they stream, so a call already on screen
            // is UPDATED in place: the row stays one, and its name is what
            // identifies it when the stream carries no call id.
            if let i = toolRow(for: row) {
                events[i].text = row.text
                if row.view != nil { events[i].view = row.view }
                return
            }
            events.append(row)
        case .result:
            closePhase()
            // A result joins the call above it (one row per call). With no call
            // to join it keeps its own row, folded as it always was.
            guard let i = toolRow(for: nil) else { events.append(row); return }
            // The live output was the RUNNING command's; the result replaces it
            // (the row draws the result's own rows from here on), so the copy
            // goes rather than sitting under the finished output.
            events[i].liveRows = []
            // The verdict was already read off this event while it was decoded,
            // when its call was in the same batch; a result that arrived alone
            // (the call long drawn) is judged here, by the same rule.
            let good = row.ok ?? Self.succeeded(row)
            events[i].ok = good
            // A good edit said what happened in its chip; a failure says it here
            // and nowhere else, so it is kept whatever the view claims.
            events[i].result = good && ToolView.speaksForItself(row.view) ? "" : row.text
            // The call's view DESCRIBES the row (an edit's chip and diff), the
            // result's only reports ("ok", true): never overwrite the former -
            // except for a read, whose content only exists in the result.
            events[i].view = ToolView.describedBy(events[i].view, row.view)
        case .output:
            // A command printing WHILE it runs. It lands on the row its call
            // opened and nowhere else: the whole output so far REPLACES the copy
            // there, because the Mac re-sends all of it every time - so a report
            // this app missed is corrected by the next one, and there is no
            // accumulation to keep in step. No call on screen (a list starting
            // with an output event) means nothing to draw on.
            //
            // The lookup passes the ROW, so the provider's call id decides: two
            // commands in one turn are two rows, and a report must not fill the
            // wrong one - the same id rule that pairs a result with its call.
            guard let i = toolRow(for: row) else { return }
            events[i].liveRows = row.liveRows
        default:
            closePhase()
            events.append(row)
        }
    }

    /// The row a tool event belongs to. A CALL continues the row just drawn if
    /// it is the same call - by the provider's id when both have one, otherwise
    /// by name, since the arguments are re-sent as they stream in. A RESULT
    /// belongs to the call above it, which is either the call this app just drew
    /// or, in a stored session replayed as a flat list, the one before it.
    private func toolRow(for row: ChatEvent?) -> Int? {
        guard let last = events.indices.last, events[last].kind == .tool else { return nil }
        guard let row else { return last }
        if !row.callId.isEmpty && !events[last].callId.isEmpty {
            return row.callId == events[last].callId ? last : nil
        }
        return events[last].name == row.name ? last : nil
    }

    /// Did a tool result succeed? The event says it in two places and BOTH are
    /// needed: the Mac's view, when the tool has one, and the plain text, which
    /// is all a tool without a view has. A result that reports neither ("OK: 7
    /// tests passed") has succeeded - so the test is for the two ways it can say
    /// no, and everything else is a yes. Reading it as "yes only on a known ok"
    /// was how a failed call came back wearing a tick: the server's view for a
    /// plain tool is {} and the text was the only evidence there was.
    static func succeeded(_ e: ChatEvent) -> Bool {
        if e.view?.ok == false { return false }
        let t = e.text.trimmingCharacters(in: .whitespaces)
        return !t.hasPrefix("Error") && !t.hasPrefix("Not run")
    }

    /// The turn really is running on the Mac now (the stream's `live` counters),
    /// so the thought it is writing may be timed from here. Everything before
    /// this arrived as a replay of words already written, which is why showing up
    /// in the middle of a thought leaves it unwatched - and, when it folds, with
    /// no duration rather than a fabricated "1s".
    private func markWatched() {
        for i in events.indices where events[i].open && events[i].kind == .thought && !events[i].watched {
            events[i].started = Date()
            events[i].watched = true
        }
    }

    /// A phase boundary: a tool call, a result, or the end of the turn. The
    /// thought that was streaming folds into one dim line (with its duration, if
    /// this app was watching when it started), and on a finished turn nothing
    /// keeps taking text - so the next turn cannot append to a bubble from the
    /// previous one.
    private func closePhase(everything: Bool = false) {
        for i in events.indices where events[i].open {
            if events[i].kind == .thought {
                events[i].open = false
                // A duration needs a clock that started while the thought was
                // still being written (markWatched) and at least two seconds of
                // it; anything else - a thought that arrived folded with a
                // reopened session, or one this app caught mid-flight - says
                // "thought" instead of inventing a number. Timing it from the
                // moment its rows were decoded is what made every line read
                // "thought for 1s".
                if events[i].watched {
                    let secs = Int(Date().timeIntervalSince(events[i].started))
                    if secs >= 2 { events[i].secs = secs }
                }
            } else if everything {
                events[i].open = false
            }
        }
    }
}

// MARK: - rows

struct EventRow: View {
    let event: ChatEvent
    let api: BishopAPI
    @Binding var fullPicture: String?
    /// Open another conversation from a ROW (a subagent's line): the chat's own
    /// route, so a tap on one is treated exactly like a tap on it in the drawer.
    var onOpenSession: (String) -> Void = { _ in }
    /// Restore this chat to the point before a message, from the button beside it.
    /// Optional so every other caller of EventRow stays as it was.
    var onRestore: ((Int) async -> Void)?

    var body: some View {
        switch event.kind {
        case .user:
            // Alex: "for my bubbles keep padding at left so we see that it is
            // from my side". Then, on the first attempt: "my bubble now is in
            // the middle because you made padding from both sides". Both are
            // right, and the middle is what a LEADING-aligned full-width bubble
            // looks like: its text is long enough to fill the row, so it ends up
            // with a gap on each side and belongs to nobody.
            //
            // So the row keeps the side it always had - TRAILING - and the 14pt
            // at the leading edge is a CAP, not an alignment: a short "ok" still
            // hugs the right edge, a long paragraph stops 14pt short of the left
            // one. The two speakers are still inset from each other's side only
            // (the answer takes 14 at the trailing edge, see below), which is
            // what says who is talking; the bubble's own 14 inner padding is what
            // keeps its text off the screen's right edge.
            VStack(alignment: .trailing, spacing: 6) {
                HStack(alignment: .bottom, spacing: 6) {
                    // The way BACK, beside his own words (Alex, 2026-12-10: "a simple
                    // button before my bubble is enough and would not take much
                    // space"). Only on a bubble the page gave an index for - a live
                    // turn's bubble is drawn before the index is known, and a chat
                    // stored before checkpoints existed has none.
                    if event.index >= 0, let onRestore {
                        Button { Task { await onRestore(event.index) } } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Restore to before this message")
                    }
                    if !event.text.isEmpty {
                        // Alex: "I see copy and share when I press on the answer
                        // bubble but I don't see it on my input bubbles". The
                        // answer's menu is not a menu this app draws - it is what
                        // iOS offers for SELECTABLE text, and the answer has had
                        // `.textSelection(.enabled)` since it was written while the
                        // user's bubble never did. Without it a long press on his
                        // own words is a long press on nothing, which is why his
                        // side echoed what he had just typed instead of letting him
                        // take it away.
                        Text(event.text).font(.system(size: 15, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(Color(white: 0.17)).clipShape(RoundedRectangle(cornerRadius: 20))
                    }
                }
                if !event.imagePath.isEmpty {
                    AsyncImage(url: api.imageURL(event.imagePath)) { $0.resizable().scaledToFill() }
                        placeholder: { Color.gray }
                        .frame(height: 90).frame(maxWidth: 160).clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 14)
        case .files:
            // What the turn changed on disk, under the answer it belongs to. Folded
            // to one line by default: a turn that touched twenty files is still one
            // row in a transcript, and the paths are one tap away.
            FilesRow(files: event.files)
        case .answer:
            Text(event.text).font(.system(size: 15, design: .monospaced))
                .textSelection(.enabled)
                .padding(.trailing, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .thought:
            ThoughtBlock(text: event.text, secs: event.secs, running: event.open)
        case .recall:
            RecallRow(text: event.text)
        case .tool:
            // One row per call: the call is the summary, the result is inside the
            // fold. An EDIT is drawn the way VS Code draws one, and a READ of a
            // file and a SEARCH of the tree wear the SAME chip - the thing with
            // its blue glyph (a file, a magnifier) and, for a read, the lines it
            // covered, for a search, how much it found. The edit opens on arrival
            // (the diff is the point and is written down nowhere else); the read
            // and the search are born folded, so a whole file - or 300 hits -
            // stays one tap away. The full call stays one tap further in.
            // The STYLED kinds (edit, read, search, shell) are drawn by the chip
            // below; an UNSTYLED one is NOT - its view carries a name and a
            // duration, which ToolRow draws, and handing it to EditChip would draw
            // a file chip with no file, no glyph and no diff. So the test is for
            // the styled kinds, not for "has a view": every tool has a view now.
            if let v = event.view, ToolView.styles(v) {
                EditChip(view: v, raw: event.text, result: event.ok == false ? event.result : "",
                         ok: event.ok, live: event.liveRows)
            } else {
                ToolRow(event: event)
            }
        case .result:
            // A tool result with no call above it to join. Folded, as before.
            if let v = event.view, v.kind == "ok", v.ok { EmptyView() }
            else if let v = event.view, ToolView.styles(v) {
                EditChip(view: v, raw: "", result: event.ok == false ? event.text : "")
            } else if let v = event.view, v.kind == "unstyled" {
                // Its call is gone from the transcript (a chat that began after
                // the call, or a row the server re-sent on its own). The answer is
                // all there is to show, so it is shown in the plain fold - the one
                // place that draws text and nothing else.
                Collapsible(summary: v.title, text: event.text, mono: true, tint: .gray)
            } else { Collapsible(summary: event.name, text: event.text, mono: true, tint: .gray) }
        case .output:
            // A command's output while it runs belongs to the row its call opened
            // (`merge` puts it there). With no such row on screen - a transcript
            // that began mid-run - there is nowhere to draw it, and the result
            // will carry the whole output anyway.
            EmptyView()
        case .image:
            // Bound BOTH sides: a phone screenshot is 20:1 tall, so capping only
            // the height leaves a column of black stretching the whole row.
            VStack(alignment: .leading, spacing: 4) {
                AsyncImage(url: api.imageURL(event.imagePath)) { img in
                    img.resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 320, maxHeight: 300, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .onTapGesture { fullPicture = event.imagePath }
                } placeholder: { ProgressView().tint(.gray).frame(width: 120, height: 120) }
                if !event.name.isEmpty {
                    Text(event.name).font(.caption2).foregroundStyle(.gray)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .info:
            if event.session.isEmpty {
                Text(event.text).font(.system(size: 12, design: .monospaced)).foregroundStyle(.gray)
            } else {
                // A SUBAGENT's row (BishopAPI's "subagent" case): one quiet line,
                // and the id is a way IN to the conversation it worked in - which is
                // where the working-out is, since its one answer is all that comes
                // back here. Tapping it asks for that chat through the SAME route a
                // drawer row takes (MenuRequest), so what an id means stays written
                // once (carry(_:)).
                SubagentRow(text: event.text, session: event.session) { onOpenSession(event.session) }
            }
        case .error:
            Text("Error: \(event.text)").font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Color(red: 1, green: 0.6, blue: 0.6))
                .padding(10).background(Color(red: 0.16, green: 0.08, blue: 0.09))
                .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    /// Tool arguments are a JSON string; a folded line is readable as one object
    /// per line, but showing raw JSON keeps it honest and copyable.
    static func prettyJSON(_ s: String) -> String? {
        guard let d = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d),
              let p = try? JSONSerialization.data(withJSONObject: o,
                                                  options: [.prettyPrinted, .withoutEscapingSlashes]),
              let t = String(data: p, encoding: .utf8) else { return nil }
        return t
    }
}

/// A SUBAGENT's line: one quiet row in the transcript of the chat that asked for
/// it, saying what the child was asked and what it answered - and OPENING the
/// child's own conversation on a tap.
///
/// The tap is the whole reason this is a row of its own rather than an .info line:
/// a subagent's answer comes back as ONE compact reply on purpose (that is what
/// keeps the parent's context from filling with work it does not need), so the
/// working-out it did instead lives in its transcript - logs/history_<child>.json,
/// which the Mac serves like any other chat. Two taps is the difference between
/// "it said 412 files" and being able to check why.
struct SubagentRow: View {
    let text: String
    let session: String
    let onOpen: () -> Void              // the chat's own, so a subagent is opened like any other chat

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "person.2.wave.2")
                .font(.system(size: 10))
                .foregroundStyle(.gray)
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.gray)
                .underline()
        }
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
    }
}

/// An UNSTYLED tool - Alex's word (2026-10-18) for a tool call with no view of
/// its own: everything but an edit, a read, a search and a command - which Alex
/// calls the "styled" kinds. It is drawn as the SAME chip as they are, one row
/// with a tick and a name, because from here a tool call is a tool call: what
/// makes the styled kinds special is their CONTENT (a diff, a file, hits, a live
/// output), never their frame. Alex asked for exactly this and drew the line
/// himself: "I want to change only styling of tools that has no special style -
/// don't change what already works."
///
/// It was a yellow "name {json}" line, clamped to two lines, with its arguments,
/// its result and its own JSON jumbled into one disclosure - so the same call
/// looked like a different feature depending on whether the Mac happened to know
/// how to draw it.
///
/// THE NAME IS ALL THE CALL SAYS: the arguments are JSON, and JSON on a phone is
/// noise. A tap folds the call out (pretty-printed, because it is also for
/// copying) and the answer under it - a failure opens itself, since its reason is
/// written down nowhere else. Which means the CALL carries no text and the ROW
/// carries the answer (`ChatEvent.result`), the way a shell row does: the call is
/// what was asked, the result is what came back, and neither belongs in the
/// other's place.
struct ToolRow: View {
    let event: ChatEvent
    @State private var open = false

    /// The call has not answered yet, so there is nothing true to say about it:
    /// `ok` is nil until the result lands. The verdict is drawn only once it is
    /// known, exactly as the chip does it - a cross beside a call that is merely
    /// still running would be a lie, and the old row (which drew the mark only
    /// `if let ok`) was right about that.
    private var ok: Bool? { event.ok }

    /// What the row says happened: "Running" until the answer lands, then "Ran"
    /// or "Failed" - the words the Mac uses for a command, because this row is
    /// its shape. Alex, 2026-10-18: "run_shell shows type of execution, add it to
    /// unstyled tools" - so the UNSTYLED label is the TYPE OF EXECUTION (how it
    /// went), never the name of the thing acted on: nothing here acted on a file,
    /// and "Ran" is true of a weather lookup as much as of a command.
    ///
    /// The NAME is the box, the way a file's name is the box in an edit's chip,
    /// and it wears its PARENTHESES - `search_memory()` - because what the box
    /// names is a function being called, which is what Alex asked for: "to
    /// unstyled tools add also () at the end so we see it is a function."
    private var label: String {
        guard let ok else { return "Running" }
        return ok ? "Ran" : "Failed"
    }

    /// The tool's name as a CALL: `search_memory()`. An unstyled tool has no file
    /// and no command to name, so its own name is all the box can hold - and the
    /// parentheses are what say "this was invoked" rather than "this is a thing".
    /// Taken from the Mac's view when there is one (it is the Mac that knows the
    /// name was a call), with the same thing built here as the fallback for a
    /// transcript from an older Mac.
    private var call: String { event.view?.title ?? (event.name + "()") }

    /// How long the tool took - the figure a command has always worn beside its
    /// box, which Alex asked for here: "there are (), but no time of execution,
    /// add it so it as on run_shell." Only the Mac can know it (a client is sent
    /// events, not timings), and it is present only for a call that really
    /// finished, so a row with nothing to say simply says nothing.
    private var span: String { event.view?.span ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let ok {
                    Text(ok ? "\u{2713}" : "\u{2717}")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(ok ? ToolRow.green : ToolRow.red)
                }
                Text(label).font(.system(size: 14)).foregroundStyle(Color(white: 0.62))
                Text(call)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(white: 0.92)).lineLimit(1)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color(white: 0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(white: 0.2)))
                // The duration sits AFTER the box, where a read's ", lines 1 to
                // 19" and a search's ", 2 files" sit - a command's is the exception
                // because it rides inside its own box.
                if !span.isEmpty {
                    Text(span).font(.system(size: 12)).foregroundStyle(Color(white: 0.42))
                }
            }
            if open {
                if let args = EventRow.prettyJSON(event.text), !event.text.isEmpty {
                    Text(args).font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.gray)
                }
                if !event.result.isEmpty {
                    Text(event.result).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ok == false ? ToolRow.red.opacity(0.9) : Color(white: 0.7))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onTapGesture { toggle() }
        // A failure opens itself: both halves are needed - onAppear for a session
        // replayed from disk (the row arrives with ok already false, so nothing
        // ever CHANGES), onChange for the live stream.
        .onAppear { if ok == false { open = true } }
        .onChange(of: event.ok) { _, now in if now == false { open = true } }
    }

    private func toggle() { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } }

    private static let green = Color(red: 0.4, green: 0.85, blue: 0.5)
    private static let red = Color(red: 1.0, green: 0.45, blue: 0.45)
}

/// Bishop's thoughts: dim, and folded the moment the answer or a tool call begins
/// - the web UI's details/summary, one tap to read again.
///
/// The label is the state, in three words: "thinking..." while the thought runs,
/// "thought" when it is over but no duration was measured (a session read back
/// from disk carries no timings, and the app may have caught a turn already in
/// flight), "thought for Ns" when this app clocked it.
struct ThoughtBlock: View {
    let text: String
    let secs: Int               // 0 while the thought is still running
    let running: Bool           // the turn is being written right now
    @State private var expanded = false
    /// The tallest this block has ever been. It only ever goes up, and the block
    /// never renders shorter than it - see body.
    @State private var held: CGFloat = 0

    /// Past this the block stops growing and scrolls inside itself, so a long
    /// paragraph cannot take the screen away from the transcript.
    private static let maxBody: CGFloat = 180

    private var label: String {
        if running { return "thinking..." }
        return secs > 0 ? "thought for \(secs)s" : "thought"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    // The marker sits in the same 12pt LEAD SLOT a chip puts its
                    // tick (or its wheel) in, so the two labels start on one line
                    // - Alex, 2026-10-27: "it is not aligned to left, not same as
                    // other chips". Bare, the marker is ~7pt narrower than a tick
                    // and dragged "thought" left of every "Ran". Measured on the
                    // simulator: slot 12 puts both labels at x = 25, slot 10.5 puts
                    // the thought label at 20 - this number is the one that aligns.
                    Text("▸").font(.caption2)
                        .frame(width: 12, alignment: .leading)
                    // 14pt, the size of a chip's own label - Alex: "make thinking
                    // chip to be same font size as 'running'". And the chip's ink
                    // exactly (Color(white: 0.62)): .gray measured 0.22 white
                    // against the chip label's 0.62, so with the size right the
                    // label was still visibly a different grey.
                    Text(label).font(.system(size: 14))
                }.foregroundStyle(ThoughtBlock.ink)
            }
            .buttonStyle(.plain)
            if show {
                if expanded { whole } else { liveParagraph }
            }
        }
    }

    /// A chip label's own grey, named once: the thought line and the rows around
    /// it must not be two different greys.
    static let ink = Color(white: 0.62)

    /// While a thought is being written, only its LAST PARAGRAPH is on screen -
    /// the line Bishop is on now, the way Apollo streams a reasoning summary. The
    /// paragraph is REPLACED as soon as a blank line follows it, so the block
    /// stays one paragraph tall instead of growing a wall of text. Open it (a tap)
    /// and the whole thought is there, capped and scrollable.
    ///
    /// A FOLDED thought shows no body at all, just its one-line label: it is
    /// over, its reasoning is noise by then, and a finished thought that kept its
    /// text would leave a screen of grey behind every tool call - which is what
    /// the web page's collapsed details element avoids.
    ///
    /// Empty text while running is legitimate and shows NOTHING: a thought that
    /// has sent only "#" or a blank line so far has no paragraph yet, and an
    /// empty line under the label would just push the transcript around.
    private var whole: some View { clipped { Text(text) } }

    /// The paragraph being written, held at its own bottom as it grows: past
    /// maxBody the block keeps its height and the newest line is the one in
    /// sight, which is the whole point of showing only the live paragraph. Each
    /// paragraph starts at the top instead of at the offset of the one it
    /// replaced.
    private var liveParagraph: some View {
        ScrollViewReader { proxy in
            clipped { Text(lastParagraph) }
                .onChange(of: lastParagraph) { _, _ in
                    proxy.scrollTo("tail", anchor: .bottom)
                }
        }
    }

    private func clipped<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content()
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(white: 0.55))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(height: 1).id("tail")
            }
            // Measured on the INNER stack, which the ScrollView lays out at its
            // own natural height: were this on the ScrollView instead, the frame
            // below would be proposed to it and the reader would just measure
            // back the height it had been handed. Peaks only, so a paragraph
            // replaced by a shorter one does not make the block shrink.
            .background(GeometryReader { g in
                Color.clear.onChange(of: g.size.height) { _, h in
                    let capped = min(h, Self.maxBody)
                    if capped > held { held = capped }
                }
            })
        }
        // The HEIGHT half of "scroll down only", and the one that actually
        // matters: while a thought runs it is rewritten paragraph by paragraph,
        // and a paragraph is any number of lines, so the block's natural height
        // breathes. Every one of those changes moves whatever is on screen -
        // which is what Alex kept seeing, and no scroll rule can undo it. Holding
        // the tallest height the thought has reached makes the block a fixed
        // panel: it only ever grows, so the only thing left to do with the
        // transcript is follow the new line DOWN.
        .frame(height: held > 0 ? held : nil)
        // Shorter than the cap means there is nothing to scroll: no bounce, no
        // rubber band, the block simply sits there at its natural height.
        .scrollBounceBehavior(.basedOnSize)
        .padding(.leading, 8)
        .overlay(alignment: .leading) { Rectangle().frame(width: 2).foregroundStyle(Color(white: 0.25)) }
    }

    private var show: Bool { expanded || (running && !lastParagraph.isEmpty) }

    /// Everything after the last blank line, which is what the model has just
    /// written. Two traps, both from the fact that this runs on half a streamed
    /// thought: the trailing newlines already received for the paragraph that has
    /// not started yet must be dropped (or the block would render EMPTY the
    /// moment the model ends a line - the text ends in "\n"), and a paragraph
    /// that is blank on the inside is not a paragraph. Splitting on `.newlines`
    /// rather than on the two-character string "\n\n" also makes CRLF one
    /// separator instead of two, which needs no special case at all.
    private var lastParagraph: String {
        let lines = text.components(separatedBy: .newlines)
        func blank(_ i: Int) -> Bool { lines[i].trimmingCharacters(in: .whitespaces).isEmpty }
        var end = lines.count
        while end > 0 && blank(end - 1) { end -= 1 }        // the not-yet-started tail
        var start = end
        while start > 0 && !blank(start - 1) { start -= 1 }  // back to the blank line before it
        return lines[start..<end].joined(separator: "\n")
    }
}


/// The wheel a COMMAND's row wears while it runs, in the place every other chip
/// puts its glyph - a standard spinning wheel, which is what Alex asked for there.
///
/// It is drawn rather than borrowed from ProgressView because a ProgressView
/// carries a system control's size and tint and cannot be asked to sit exactly
/// where a file glyph would. The ring spins on a REPEATING animation started in
/// onAppear with withAnimation: `.animation(_:value:)` on a state set in the same
/// pass as the insertion is COALESCED and the ring then never moves at all -
/// verified on the simulator by diffing two frames of a running row (0 pixels
/// moved), and it is the whole point of the row.
struct ChipWheel: View {
    @State private var on = false
    var body: some View {
        Circle()
            .trim(from: 0, to: 0.75)
            .stroke(Color(white: 0.62), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            .frame(width: 10, height: 10)
            .rotationEffect(.degrees(on ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 0.7).repeatForever(autoreverses: false)) {
                    on = true
                }
            }
    }
}

/// A file edit, a file read or a search, drawn the way VS Code writes it in a
/// transcript: the thing in a chip - its glyph in blue, its name, what this call
/// did to it - and the content under it. A read says ", lines 1 to 19" after the
/// chip, a search ", 2 files", an edit says nothing there because its counts are
/// inside it. All three kinds are this one body, because one view means one
/// place to fix.
struct EditChip: View {
    let view: ToolView
    let raw: String
    var result = ""                     // a failure's own words, if it had any
    var ok: Bool? = nil                 // nil until the result arrived
    /// A running command's output so far, straight off its row (`ChatEvent
    /// .liveRows`) - beside `view` rather than inside it because it is the ROW's
    /// state, like `result` and `ok`: it arrives after the call's view was built,
    /// and the view it belongs to is the same view the whole time.
    var live: [ToolView.Row] = []
    /// nil until the user taps: a READ and a SEARCH are born folded, an EDIT (a
    /// diff, and the only place those lines are written down) is born open. Alex
    /// asked for the read to stop dumping a whole file into the transcript on
    /// arrival - and a search is the same case, at 300 hits.
    ///
    /// A COMMAND follows its own life: open WHILE IT RUNS, folded the moment it
    /// has answered - Alex, 2026-10-27: "when run_shell is running on ios, make it
    /// open by default, and close it when finished." The box is therefore open for
    /// exactly the run (`ok` is nil until the result lands) and folds itself when
    /// the answer arrives, so a turn of several commands does not leave a wall of
    /// finished output behind. A row replayed from a stored session arrives with
    /// `ok` already set and is born folded, so nothing flickers open on replay.
    /// `stream` still travels on the row - it is what the wheel in the chip hangs
    /// on - but it does not decide whether the box is open.
    @State private var tapped: Bool? = nil
    @State private var showCall = false
    /// Has the run outlived `slowRun`? A command opens its box only after this
    /// turns true - see `open`.
    @State private var slow = false

    private var read: Bool { view.kind == "read" }
    private var search: Bool { view.kind == "search" }
    /// A COMMAND: the box holds the command, the verdict is its exit code and the
    /// duration rides inside the box (it is the figure for the command it timed).
    /// It is the only chip drawn while it is STILL HAPPENING - the call arrives
    /// before the tool has answered, and that is what the wheel is for.
    private var shell: Bool { view.kind == "shell" }
    /// Is this command being drawn WHILE it runs? Then what the box draws is the
    /// output so far (`liveRows`) until the result lands, and the box is open -
    /// see `open` below.
    private var streaming: Bool { shell && view.stream }
    /// Open while running, closed when finished: `ok` is nil until the result
    /// lands, so this is true for exactly the run. A running command is the one
    /// chip with something to show before it has an answer - its output, arriving
    /// line by line - and once it has one the reader should not be pushed further
    /// down a wall of finished output.
    /// BUT NOT FOR A FAST COMMAND. Alex, 2026-11-01: "most of run_shell are very
    /// fast and there is no point to open them and collaps in fraction of second.
    /// Lets make it so that if command is less then 1 second it stays closed, and
    /// only openes after 1 second." So the box waits `slowRun` before it opens at
    /// all: a command answered inside that second is drawn folded from its first
    /// frame, with no flash of a box opening and closing.
    ///
    /// The wait measures the RUN and nothing else: `ok` is nil for exactly the run
    /// (the result is what sets it), and the timer checks it again before opening.
    /// Nothing has to be cancelled either - once the answer has landed `open` is
    /// false whatever `slow` says, so a fast command's timer expires into a row
    /// that was already closed.
    private var open: Bool { tapped ?? (shell && ok == nil && slow) }
    /// How long a command may take before its box is worth opening.
    private static let slowRun: UInt64 = 1_000_000_000     // 1s in nanoseconds
    /// A command's lines: the LIVE output while it runs, the result's own once it
    /// has answered. `liveRows` is empty in every case but a running command, so
    /// this is the result's rows in practice - and the two can never be shown at
    /// once, because `merge` clears the live copy when the result lands.
    ///
    /// A running command with NOTHING to show draws nothing at all. Alex asked for
    /// the "waiting for output" placeholder to go (2026-10-15): the wheel beside
    /// "Running" already says the command is going, so a card saying it in words
    /// was one thing too many - and with the command on a terminal (tools.py) the
    /// first line now arrives promptly, so the empty moment is brief in any case.
    private var bodyRows: [ToolView.Row] { live.isEmpty ? view.rows : live }
    private func toggle() { withAnimation(.easeInOut(duration: 0.15)) { tapped = !open } }
    /// A read carries the span of lines it covered, a search how much it found;
    /// an edit's counts are already in the chip, so it says nothing out here. A
    /// command's duration is in its box, so a comma out here would separate two
    /// things that belong together.
    private var span: String {
        (read || search) && !view.span.isEmpty ? ", \(view.span)" : ""
    }
    /// What the chip says happened. A command's is the only one that changes by
    /// itself: its call has run nothing yet, so it says Running until the exit
    /// code arrives - the wheel beside it is that same fact, drawn.
    private var label: String {
        if !view.subtitle.isEmpty { return view.subtitle }
        return read ? "Read" : search ? "Found" : shell ? "Running" : "Edited"
    }
    /// A command's own words are already in view.note (the tool's reason for
    /// killing it) and its output is the rows, so the raw result text would say
    /// the same thing twice. Every other chip has nowhere else to put it.
    private var shownResult: String { shell ? "" : result }
    /// An edit counts +/- in green and red; a read's or a search's chip holds only
    /// the name, so a read of ONE line needs its span out there to say anything.
    private var counts: Text? {
        if read || search || shell { return nil }    // only an edit counts lines
        guard view.added > 0 || view.removed > 0 else { return nil }
        let plus = view.added > 0 ? Text("+\(view.added)").foregroundStyle(EditChip.green)
                                  : Text("")
        let gap = view.added > 0 && view.removed > 0 ? Text(" ") : Text("")
        let minus = view.removed > 0 ? Text("-\(view.removed)").foregroundStyle(EditChip.red)
                                     : Text("")
        return plus + gap + minus
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                // The tick leads, the way the reference draws it: tick, label,
                // then the file. A chip starts with its tick already in place
                // (the row appears after the tool ran or is replaying a finished
                // turn), and mark() rewrites it if the result says otherwise.
                //
                // A COMMAND wears the WHEEL here until its exit code arrives: it
                // is the only row that exists before it has an answer, so the
                // verdict and the waiting are ONE slot - otherwise the check would
                // appear somewhere the wheel never was, and the row would jump
                // sideways the moment the command finished. The slot is a fixed
                // width for the same reason.
                if shell {
                    Group {
                        if let ok {
                            Text(ok ? "\u{2713}" : "\u{2717}")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(ok ? EditChip.green : EditChip.red)
                        } else {
                            ChipWheel()
                        }
                    }
                    .frame(width: 12, alignment: .leading)
                } else if let ok {
                    Text(ok ? "\u{2713}" : "\u{2717}")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(ok ? EditChip.green : EditChip.red)
                }
                // Alex: "make 'Read'/'Ran' on chips a bit smaller, same size as
                // the text inside the chip" - then, once he saw it, "label only
                // 14px". It had no font at all, so it fell back to the body size
                // (17pt) and stood taller than the very box it labels.
                Text(label).font(.system(size: 14)).foregroundStyle(Color(white: 0.62))
                // The box and the span are ONE group, so the ", lines 1 to 19"
                // hugs the box instead of floating a stack-spacing away from it.
                HStack(spacing: 0) {
                    HStack(spacing: 5) {
                        // The glyph in its blue: a pencil for an edit, a FILE for
                        // a read - which is what says "this was read, not
                        // changed" at a glance - and a MAGNIFIER for a search,
                        // which looked instead of finding what it named. It was
                        // briefly a language badge (TS, PY) and Alex asked for
                        // the glyph back.
                        //
                        // A command's glyph slot is left empty: its wheel and then its
                        // verdict are in the lead slot, so a second mark inside
                        // the box would be the same thing said twice. Every other
                        // chip's glyph says WHAT was acted on (a file, a
                        // magnifier), which is why this is the one exception.
                        if !shell {
                            Image(systemName: search ? "magnifyingglass"
                                                     : read ? "doc.text" : "pencil.tip.crop.circle")
                                .font(.system(size: 12, weight: .bold)).foregroundStyle(EditChip.blue)
                        }
                        Text(view.title).foregroundStyle(shell ? EditChip.warm : Color(white: 0.92))
                            .lineLimit(1)
                        if !shell { counts }
                        // A command's duration rides IN its box, right after the
                        // command it timed - the same place the browser draws it
                        // - so the two figures cannot be separated by a row that
                        // ran out of width.
                        if shell && !view.span.isEmpty {
                            Text(view.span).foregroundStyle(Color(white: 0.5))
                                .padding(.leading, 8)
                        }
                        // The command gives way when the row runs out of width,
                        // never the duration: a long command used to push "9.63s"
                        // off the right edge of a phone.
                    }
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color(white: 0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(white: 0.2)))
                    if !span.isEmpty {
                        Text(span).font(.system(size: 12)).foregroundStyle(Color(white: 0.42))
                    }
                }
                // THE WHOLE ROW OPENS THE FOLD, not just the box. The tap used to sit
                // on the box alone, so pressing the label ("Ran"), the tick or the
                // duration did nothing - measured on the simulator, where a tap on
                // the row's own text left the fold shut. Alex taps a row, not a box.
                .contentShape(Rectangle())
                .onTapGesture { toggle() }
            }
            // What a search did NOT cover ("hidden folders skipped; result limit
            // reached"), or why a command was killed. It is outside the fold on
            // purpose: a list that stopped early reads as the whole tree unless
            // this is in sight, and the fold is exactly where a reader would not
            // look. A command's is a FAILURE, so it keeps the red.
            if !view.note.isEmpty {
                Text(view.note).font(.system(size: 10.5))
                    .foregroundStyle(shell && ok == false ? EditChip.red.opacity(0.9)
                                                          : Color(white: 0.45))
            }
            if open, !bodyRows.isEmpty || !shownResult.isEmpty {
                if !bodyRows.isEmpty {
                    // Scrolls sideways rather than wrapping: a wrapped line pushes
                    // its continuation under the +/- marker, and the marker is what
                    // the eye follows down the block. It scrolls DOWNWARDS too, and
                    // is bounded - see the frame below the reader.
                    ScrollViewReader { box in
                        ScrollView([.horizontal, .vertical]) {
                            VStack(spacing: 0) {
                                    ForEach(Array(bodyRows.enumerated()), id: \.offset) { i, r in
                                        Text(r.tag == "gap" ? "" : Self.marked(r))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(r.tag == "eq" ? Color(white: 0.55) : EditChip.fg(r.tag))
                                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 4).padding(.vertical, 0.5)
                                            .background(EditChip.bg(r.tag))
                                            .id(i)
                                    }
                                }
                        }
                        // A running command is read from its END, so the box
                        // follows its own new lines the way a terminal does. One
                        // turn later, because the new rows are not laid out yet
                        // when the count changes and a scroll to an id that has
                        // no position yet goes nowhere (measured: the box stayed
                        // on its first screenful while the command ran).
                        .onChange(of: bodyRows.count) { _, n in
                            guard streaming, n > 0 else { return }
                            DispatchQueue.main.async {
                                var t = Transaction()
                                t.disablesAnimations = true
                                withTransaction(t) { box.scrollTo(n - 1, anchor: .bottom) }
                            }
                        }
                    }
                    // THE BOX HAS A HEIGHT LIMIT. Alex, 2026-10-31: "run_shell
                    // has no limit for height I think and can extend scroll
                    // context by a lot" - MEASURED on the simulator: one command
                    // at the server's own 80-row cap grew the transcript from
                    // 2027 to 3180 (1153pt, a screen and a half), and folding it
                    // left a gap of exactly that much empty black below the last
                    // message. With `maxHeight` the box scrolls inside itself, so
                    // nothing is missing and the transcript's height stops
                    // depending on how loud the command was.
                    //
                    // Despite the frame, does it still OVERFLOW? The scroll
                    // INDICATOR answers that, and it is the honest answer: it
                    // appears exactly while there is more, at whichever edge has
                    // it. A fade of mine would have had to guess - a top fade on a
                    // box the reader is at the top of says "there is more above"
                    // when there is nothing.
                    .frame(maxHeight: blockCap)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(white: 0.16)))
                    .onTapGesture { showCall.toggle() }   // a second tap shows how it was called
                    if showCall {
                        Text(EventRow.prettyJSON(raw) ?? raw)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.gray).padding(.leading, 4)
                    }
                }
                // A FAILED edit or read has one thing to say that the chip cannot:
                // the tool's own message ("old_text not found in X", "no such
                // file"). It goes in the fold and is never folded away by us.
                if !shownResult.isEmpty {
                    Text(shownResult).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(EditChip.red.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // A command's box waits `slowRun` before it opens (see `open`). Hung on
        // the BODY and only there: the row appears with the CALL, so that is the
        // run's own clock. Replayed rows arrive with `ok` set and are never
        // timed, and a fast command's timer expires into an already closed row,
        // which is why nothing has to cancel it.
        .task {
            guard shell, ok == nil else { return }
            try? await Task.sleep(nanoseconds: Self.slowRun)
            guard ok == nil else { return }
            withAnimation(.easeInOut(duration: 0.15)) { slow = true }
        }
    }

    /// The +/- marker in place of a line-number column: the column is a fifth of a
    /// phone's width, and the marker is what the eye actually follows. A search
    /// hit is neither added nor removed, so it carries no marker at all.
    private static func marked(_ r: ToolView.Row) -> String {
        r.tag == "hit" ? r.text : (r.tag == "add" ? "+ " : r.tag == "del" ? "- " : "  ") + r.text
    }
    private static let blue = Color(red: 0.35, green: 0.65, blue: 1.0)
    /// What a COMMAND's box is written in: the warm ink of a terminal prompt, the
    /// way the reference (VS Code's own transcript) paints it. A command is the
    /// one chip whose content is something someone TYPED, so it is the one that
    /// gets to look like shell.
    private static let warm = Color(red: 0.91, green: 0.75, blue: 0.49)
    private static let green = Color(red: 0.4, green: 0.85, blue: 0.5)
    private static let red = Color(red: 1.0, green: 0.45, blue: 0.45)
    private static func fg(_ tag: String) -> Color {
        // A hit is the whole point of its row, so it is the brightest thing in it.
        tag == "hit" ? Color(white: 0.72) : tag == "add" ? green : tag == "del" ? red : .gray
    }
    private static func bg(_ tag: String) -> Color {
        switch tag {
        case "add": return green.opacity(0.12)
        case "del": return red.opacity(0.12)
        default: return .clear
        }
    }
}

/// A tool call or its result: one dim line, the full text folded away.
struct Collapsible: View {
    let summary: String
    let text: String
    var mono = true
    var tint: Color = .gray
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(summary).font(.system(size: 12, design: mono ? .monospaced : .default))
                .foregroundStyle(tint.opacity(0.8)).lineLimit(1)
                .onTapGesture { withAnimation { open.toggle() } }
            if open, !text.isEmpty {
                Text(text).font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.gray).textSelection(.enabled).padding(.leading, 10)
            }
        }
    }
}

/// The memory notes this turn was answered on, as one folded line: what recall
/// pasted in front of the message, kept openable so it can be read and checked
/// rather than trusted. It is neither side of the conversation - the model read
/// it, nobody typed it - so it is a quiet grey row, not a bubble, and it is born
/// folded because the block can be a few kilobytes.
///
/// The label is the block's OWN lead-in ("recall: 3 notes for 'who is olivia'"),
/// which also names the query it was fetched for - so the line, the fold and the
/// request cannot disagree, and a weak match says so in the same place.
/// What one turn changed on disk, as the Mac's checkpoint saw it: a fold whose
/// summary is the COUNTS, so twenty touched files still read as one line.
///
/// Alex, 2026-12-10: "I also want to see the list of all files that was modified
/// during a turn, just after the turn." It is a row of its own rather than something
/// hanging off a tool call for a reason the Mac already decided: the list is the
/// TURN's, and one turn can write through several tools, a shell command and a build.
struct FilesRow: View {
    let files: [FileChange]

    private var counts: (m: Int, a: Int, d: Int) {
        (files.filter { $0.change == "M" }.count,
         files.filter { $0.change == "A" }.count,
         files.filter { $0.change == "D" }.count)
    }

    private var summary: String {
        let c = counts
        var bits: [String] = []
        if c.m > 0 { bits.append("\(c.m) changed") }
        if c.a > 0 { bits.append("\(c.a) added") }
        if c.d > 0 { bits.append("\(c.d) deleted") }
        return bits.joined(separator: ", ")
    }

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(files) { f in
                    Text(mark(f) + " " + f.path)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(color(f.change))
                        .lineLimit(1).truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 4)
            .padding(.leading, 14)
        } label: {
            Text(summary)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func mark(_ f: FileChange) -> String {
        f.change == "A" ? "+" : f.change == "D" ? "-" : " "
    }

    private func color(_ c: String) -> Color {
        c == "A" ? Color(red: 0.4, green: 0.85, blue: 0.54)
            : c == "D" ? Color(red: 1.0, green: 0.45, blue: 0.45)
            : Color(white: 0.85)
    }
}

struct RecallRow: View {
    let text: String
    @State private var open = false
    /// Draws the fold's state beside the label - the tap debug for the 2026-11-01
    /// bug where a tap on this row did nothing. Flip to false once it is settled.
    private let showTapDebug = false
    /// The block's own height, so a short recall is drawn whole and a long one is
    /// cut at `blockCap` - see the note in the fold.
    @State private var blockH: CGFloat = 0

    private var label: String {
        let first = text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        let trimmed = first.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        return trimmed.isEmpty ? "recall" : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "book.closed").font(.system(size: 10))
                Text(label).font(.system(size: 11, design: .monospaced)).lineLimit(1)
            }
            .foregroundStyle(.gray)
            // The WHOLE LINE opens the fold, not just its two words: the label is
            // a short line on a wide screen and a tap on the space beside it did
            // nothing (measured on the simulator, three taps at the row's own
            // height and one to the right of the text). A row is what a finger
            // aims at.
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } }
            // ...and it says so on screen for the length of the test: a tap that
            // registers but does not toggle is indistinguishable from a tap that
            // never landed, and that was 8 taps of guessing on 2026-11-01.
            .overlay(alignment: .trailing) {
                if showTapDebug { Text(open ? "OPEN" : "shut").font(.caption2).foregroundStyle(.orange) }
            }
            if open {
                // CAPPED, like a command's box (`blockCap`): a recall pastes the
                // memory the answer was built on, which can be a whole topic file,
                // and it used to push the question it belongs to off the screen.
                // It scrolls inside itself instead - Alex, 2026-11-01: "recall chip
                // has no height limit".
                //
                // The height is MEASURED and then clamped, not left to `maxHeight`:
                // a ScrollView has no height of its own, so `maxHeight` alone gives
                // it nothing to be tall with and the block came up one line high
                // (watched on the simulator at 09:34).
                //
                // ...and the FIRST frame must not depend on that measurement. With
                // `min(blockH, blockCap)` the frame starts at ZERO, the text is
                // never laid out, and `blockH` therefore stays 0 for ever: the row
                // said OPEN and drew nothing (caught at 09:52 by the tap marker).
                // So the cap is the default until there is a real figure, which
                // gives the text somewhere to be measured in.
                ScrollView { Text(text).frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { g in
                        Color.clear.onChange(of: g.size.height) { _, h in blockH = h }
                    }) }
                    .frame(maxHeight: blockH > 1 ? min(blockH, blockCap) : blockCap)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(white: 0.5))
                    .textSelection(.enabled)
                    .padding(.leading, 10)
            }
        }
    }
}

struct PicturePath: Identifiable { let path: String; var id: String { path } }

struct PictureView: View {
    let path: String
    let api: BishopAPI
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AsyncImage(url: api.imageURL(path)) { $0.resizable().scaledToFit() }
                placeholder: { ProgressView() }
        }
        .onTapGesture { dismiss() }
    }
}

/// The one row the transcript still owns in the connect story: a signpost, drawn
/// ONLY while the Mac is not answering.
///
/// The form it replaces (ConnectBanner: address field, token field, Connect) was
/// wrong twice over. It sat INSIDE the transcript, where it pushed the answer down
/// and had to be scrolled past, and it was the app's ONLY way to reach the address
/// - so once a stale address stopped answering, the one screen that could have
/// fixed it was the one screen the app could not reach, and the card's own
/// "Connect" button only ever retried the same stale address. Settings (menu >
/// Settings) now owns all of it; this row says so, and names the address being
/// tried, because "not connected" without an address says nothing about which Mac
/// or which lease is at fault.
struct NotConnectedRow: View {
    @ObservedObject var api: BishopAPI

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "wifi.exclamationmark")
                Text("Not connected").fontWeight(.semibold)
                Spacer()
            }
            Text("Trying \(api.host.isEmpty ? BishopAPI.DEFAULT_HOST : api.host)")
            Text("Open the menu (top left) and then Settings to set the Mac's address and the token.")
        }
        .font(.system(size: 12))
        .foregroundStyle(.gray)
        .padding(.horizontal, 14)
    }
}

// MARK: - where the transcript sits

/// Two facts about the transcript's own scroll, both straight from the OS.
///
/// `below`: is the newest line BELOW the fold? "Scroll to the bottom" is the
/// wrong move when it is already on screen - that case is the live block
/// shrinking, and pulling the chat there is the jump this design exists to
/// prevent. So the direction of the fix depends on this.
///
/// `touching`: is a finger on the transcript, or the momentum it left behind?
/// ONLY these may block following. A scroll this view makes itself arrives as
/// `.animating`, and treating that as the reader's was a bug that stopped
/// autoscroll completely: while text streams, an animation is retargeted over
/// and over, so `.animating` was nearly continuous and follow() never ran.
///
/// The division of labour, and it is what Alex's last two reports pinned down:
/// a TOUCH is the only thing that may stop following, and it stops it the instant
/// the finger lands; reaching the BOTTOM is the only thing that may start it, and
/// it starts it the instant the bottom arrives - mid-gesture, mid-momentum, even
/// while the composer is growing under a newline. Deciding either one anywhere
/// else is how the strip went orange while he was only typing.
///
/// Both need iOS 18, and a lower deployment target cannot see the API at all
/// (a missing symbol is a compile error even inside `#available`). There the
/// caller falls back to comparing content height with the viewport -
/// direction-blind, but still enough to keep a transcript that fits the screen
/// from being nudged.
/// `onScrollGeometryChange` hands these three numbers over as one value; the
/// "is the newest line below the fold?" test is made of them, and the debug strip
/// prints them raw. Boiling them down to one Bool first is exactly what hides a
/// degenerate measurement - a container of 0 reads as "below the fold" forever,
/// and then nothing can ever re-arm the follow.
struct ScrollGeo: Equatable {
    var content: CGFloat = 0
    var container: CGFloat = 0
    var offset: CGFloat = 0
    var visibleMaxY: CGFloat = 0
    /// How far the transcript is allowed to scroll on UNDER the bottom bars.
    var bottomInset: CGFloat = 0
    /// The content height the scroll actually has to travel: the transcript plus
    /// the room the bars claim below it. At the very bottom `visibleMaxY` equals
    /// this, which is what makes "am I there?" an equality and not a guess.
    var reach: CGFloat { content + bottomInset }

    /// Is any of the newest line still hidden under the bottom edge?
    ///
    /// Measured against the VISIBLE RECT, not `offset + container`. That sum was
    /// the bug on Alex's phone: under a `safeAreaBar` the bar's height is not in
    /// `containerSize`, so the sum stops 112pt short of `contentSize` - exactly
    /// the bottom bars - and the test can never see the bottom. Read off his
    /// phone at the very bottom of a 43951pt transcript: cc43951 ct291 off43548,
    /// i.e. offset + container = 43839, 112 short of the end. `below` was stuck
    /// true, `following` was therefore stuck false, and the ONLY thing left that
    /// could set it was send() - which is precisely his symptom ("follow only
    /// sets when a new message is sent... I cant reactivate it by scrolling").
    ///
    /// `visibleRect` is the part of the content actually on screen, so it carries
    /// whatever insets the bars added and cannot disagree with the view the
    /// reader is looking at.
    ///
    /// The `bottomInset` term is the second half of the same story, and Alex found
    /// it by eye: "there is now a big zone where it stays green". Comparing
    /// `visibleMaxY` with `contentSize` alone went green as soon as the END OF THE
    /// CONTENT came into view - but the transcript can still scroll 556pt further,
    /// because the bottom bars hold that much room open below it. So green arrived
    /// more than half a screen early. The bottom is `content + bottomInset`, the
    /// point where the scroll actually stops, and at the very bottom his phone
    /// reads vis48246 cc47690 - 556 apart, which is the inset, exactly.
    ///
    /// The `content <= container` half stays: a transcript that fits the screen
    /// has no bottom to reach, and `reach` would otherwise be positive for a chat
    /// that cannot scroll at all.
    var below: Bool { !(content <= container || visibleMaxY >= reach - 1) }
}

private struct TranscriptScroll: ViewModifier {
    /// The scroll's geometry, as it moves. Handed over whole rather than
    /// pre-reduced to the `below` test, so the caller can show the three numbers
    /// the test is made of - a wrong container or content height is invisible
    /// once it has been boiled down to one Bool.
    let onGeo: (ScrollGeo) -> Void
    /// Is a finger, or the momentum it left behind, moving the transcript?
    let onPhase: (Bool) -> Void

    func body(content: Content) -> some View {
        #if compiler(>=6.0)
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: ScrollGeo.self) { g in
                    ScrollGeo(content: g.contentSize.height,
                              container: g.containerSize.height,
                              offset: g.contentOffset.y,
                              visibleMaxY: g.visibleRect.maxY,
                              bottomInset: g.contentInsets.bottom)
                } action: { _, g in
                    onGeo(g)
                }
                .onScrollPhaseChange { old, new in
                    // The phases only a finger can produce. `.animating` is what a
                    // programmatic scroll looks like, and it is NOT the reader -
                    // which matters because this view's own scrolls are exactly
                    // that, and while text streams they are being retargeted
                    // constantly.
                    func byFinger(_ p: ScrollPhase) -> Bool {
                        p == .tracking || p == .interacting || p == .decelerating
                    }
                    onPhase(byFinger(new))
                }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

// MARK: - Liquid Glass
/// The composer bar, on the scroll view's edge. It used to carry the header too;
/// the top bar is now the navigation stack's own toolbar (see `chatBar`), which is
/// the only kind of bar the system can move to the side on an iPhone Duo.
///
/// `safeAreaBar` is iOS 26 only, and it is what puts a bar ON TOP of scrolling
/// content: it insets the scroll view's safe area and adds the scroll edge effect
/// - the blur that makes the content visibly slide under the bar. Both gates are
/// needed, the compiler's (the symbol does not exist before Swift 6.2 / SDK 26,
/// and a missing symbol is an error even inside #available) and the OS one.
///
/// Before 26 there is no safeAreaBar, so the old layout is kept: a VStack with
/// the bar as an ordinary row.
private struct BarsOverTranscript<B: View>: ViewModifier {
    let glass: Bool
    let bottom: B

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if glass, #available(iOS 26.0, *) {
            content
                .safeAreaBar(edge: .bottom, spacing: 0) { bottom }
        } else {
            legacy(content)
        }
        #else
        legacy(content)
        #endif
    }

    /// iOS 17-18: the bar is a row of a VStack, the transcript a plain area.
    private func legacy(_ content: Content) -> some View {
        VStack(spacing: 0) {
            content
            bottom
        }
    }
}

extension View {
    /// The surface of a bar or the composer, on the view's whole frame including
    /// its padding - so pad first and call this last. A flat fill before iOS 26,
    /// Liquid Glass on it.
    func glassBar(_ glass: Bool, radius: CGFloat, fallback: Color, tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            // Under glass the fill has to go: the material is translucent, so a
            // dark slab behind it just greys it out.
            .background(glass ? Color.clear : fallback)
            .clipShape(shape)
            .modifier(GlassOn(glass: glass, shape: shape, tint: tint))
    }
}

private struct GlassOn: ViewModifier {
    let glass: Bool
    let shape: RoundedRectangle
    /// A colour blended INTO the material, not painted over it: `Glass.tint` is
    /// the one lever that darkens liquid glass, and nil is the plain material.
    /// Alex on the composer: "input field is greyish color, while on reference
    /// picture it is more dark" - the reference bar measures RGB 2,2,2 while the
    /// untinted material over this black page measured 18,18,18, so the glass
    /// itself is the pale veil. The composer therefore asks for a black tint; the
    /// header bars, signed off as they are, keep the plain material.
    var tint: Color?

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if glass, #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(tint), in: shape)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
