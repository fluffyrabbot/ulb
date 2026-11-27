// SPDX-License-Identifier: MIT

import Foundation

/// What a reaction of the registry says of the item it is given to. The registry is
/// shown under these, one heading to each, in this order.
public enum ReactionMeaning: String, CaseIterable, Hashable, Sendable {
    /// The item is approved of, more strongly the higher the entry's grade.
    case approval
    /// The item is disapproved of, more strongly the higher the entry's grade.
    case disapproval
    /// A feeling the item gives, apart from approval and disapproval.
    case feeling
    /// What the item is kept for.
    case purpose
    /// What the item is judged to be.
    case verdict
    /// What the item is about.
    case topic
    /// An animal the item is filed under, for whatever the person takes it to stand for.
    case animal
    /// A sign of the zodiac, or another thing of astrology, the item is filed under.
    case astrology

    /// The heading the registry's entries of this meaning are shown under.
    public var title: String {
        switch self {
        case .approval: "Approval"
        case .disapproval: "Disapproval"
        case .feeling: "Feelings"
        case .purpose: "Purposes"
        case .verdict: "Verdicts"
        case .topic: "Topics"
        case .animal: "Animals"
        case .astrology: "Astrology"
        }
    }

    /// Words every entry of this meaning is found by, beside its own.
    var keywords: String {
        switch self {
        case .approval: "approval positive good"
        case .disapproval: "disapproval negative bad"
        case .feeling: "feeling feelings emotion mood"
        case .purpose: "purpose"
        case .verdict: "verdict"
        case .topic: "topic topics subject"
        case .animal: "animal animals"
        case .astrology: "astrology zodiac horoscope"
        }
    }
}

/// The reactions a person is offered to choose a button's reactions from, each with
/// what it means.
///
/// The common entries are the ones shown before any search, and most buttons are made
/// from them; the rest are found by searching. A person may still make a reaction that
/// is no entry at all.
///
/// The registry is what lets a set of reactions be told to anyone else (see
/// `ReactionSet`): an entry is named by its number, so nothing a person wrote
/// themselves is in what is told. A reaction of a store is an entry only while it
/// still has the entry's identifier, emoji and title; renamed, it is the person's own.
public enum ReactionRegistry {
    /// A reaction of the registry.
    public struct Entry: Hashable, Identifiable, Sendable {
        /// The number the entry is written as in a set's code. It is the entry's for
        /// good: a number is never given to another entry, and an entry taken out of
        /// the registry leaves its number unused.
        public let number: Int
        /// The reaction as a store first holds it. Its identifier is the one a store
        /// makes from its title, so a folder named for an entry by hand is that entry.
        public let reaction: Reaction
        public let meaning: ReactionMeaning
        /// How strong the approval or disapproval is, from 1; nil for any other meaning.
        public let grade: Int?
        /// Whether the entry is shown before any search.
        public let isCommon: Bool
        /// The words the entry is found by, in lower case: those of its title, its own
        /// keywords, those of its meaning, and its emoji.
        let searchWords: [String]
        /// The words of its title alone, in lower case.
        let titleWords: [String]

        public var id: ReactionID { reaction.id }

        init(
            _ number: Int, _ emoji: String, _ title: String, _ iconName: String, _ tint: ReactionTint,
            _ meaning: ReactionMeaning, grade: Int? = nil, _ keywords: String, isCommon: Bool = true
        ) {
            var used = Set<ReactionID>()
            self.number = number
            reaction = Reaction(
                id: UniqueNameAllocator.reactionIdentifier(title: title, used: &used), emoji: emoji, title: title,
                icon: ReactionIcon(name: iconName, tint: tint)
            )
            self.meaning = meaning
            self.grade = grade
            self.isCommon = isCommon
            titleWords = ReactionRegistry.words(of: title)
            searchWords = titleWords + ReactionRegistry.words(of: keywords) + ReactionRegistry.words(of: meaning.keywords)
                + ReactionRegistry.words(of: emoji)
        }

        // Typed constants for entries referenced directly by templates and defaults.
        public static let nice = Entry(6, "🙂", "Nice", "mood-smile", .yellow, .approval, grade: 1, "ok fine pleasant smile")
        public static let like = Entry(1, "👍", "Like", "thumb-up", .blue, .approval, grade: 2, "thumbs up yes approve")
        public static let love = Entry(2, "❤️", "Love", "heart", .red, .approval, grade: 3, "heart adore")
        public static let favorite = Entry(3, "⭐️", "Favorite", "star", .yellow, .approval, grade: 4, "favourite star best top")
        public static let treasure = Entry(7, "💎", "Treasure", "diamond", .cyan, .approval, grade: 5, "gem rare forever all time diamond")

        public static let meh = Entry(8, "😐", "Meh", "mood-neutral", .gray, .disapproval, grade: 1, "indifferent whatever neutral shrug", isCommon: false)
        public static let dislike = Entry(9, "👎", "Dislike", "thumb-down", .gray, .disapproval, grade: 2, "thumbs down no", isCommon: false)
        public static let awful = Entry(10, "🤮", "Awful", "mood-sick", .green, .disapproval, grade: 3, "gross disgusting terrible hate vomit", isCommon: false)
        public static let fThis = Entry(11, "🖕", "F This", "hand-middle-finger", .red, .disapproval, grade: 4, "middle finger rude flip off")

        public static let funny = Entry(5, "😂", "Funny", "mood-happy", .yellow, .feeling, "laugh lol haha joke humor humour")
        public static let sad = Entry(12, "😢", "Sad", "mood-sad", .blue, .feeling, "unhappy tear upset")
        public static let wow = Entry(13, "😮", "Wow", "mood-surprised", .orange, .feeling, "surprised amazing whoa")
        public static let angry = Entry(14, "😡", "Angry", "mood-angry", .red, .feeling, "mad rage furious outrage")

        public static let readLater = Entry(4, "🔖", "Read Later", "bookmark", .orange, .purpose, "bookmark reading list")
        public static let watchLater = Entry(18, "👀", "Watch Later", "eye", .indigo, .purpose, "video queue eyes")
        public static let reference = Entry(19, "📌", "Reference", "pin", .red, .purpose, "pin keep useful guide howto")
        public static let inspiration = Entry(20, "💡", "Inspiration", "bulb", .yellow, .purpose, "idea ideas inspo moodboard")
        public static let toDo = Entry(21, "✅", "To Do", "circle-check", .green, .purpose, "todo task check")
        public static let toBuy = Entry(22, "🛒", "To Buy", "shopping-cart", .green, .purpose, "shopping wishlist want cart")
        public static let giftIdeas = Entry(77, "🎁", "Gift Ideas", "gift", .pink, .purpose, "present presents gifts birthday", isCommon: false)

        public static let receipts = Entry(27, "🧾", "Receipts", "receipt", .brown, .verdict, "evidence proof screenshot record")
        public static let redFlag = Entry(28, "🚩", "Red Flag", "flag", .red, .verdict, "warning suspicious problem", isCommon: false)
        public static let cursed = Entry(29, "💀", "Cursed", "skull", .indigo, .verdict, "dead skull weird unholy")
        public static let clown = Entry(36, "🤡", "Clown", "mood-crazy-happy", .orange, .verdict, "ridiculous fool circus joke")
        public static let cap = Entry(80, "🧢", "Cap", "eye-question", .blue, .verdict, "lie lying false fake untrue", isCommon: false)
        public static let iconic = Entry(82, "👑", "Iconic", "crown", .yellow, .verdict, "icon legend classic queen king", isCommon: false)

        public static let music = Entry(37, "🎵", "Music", "music", .purple, .topic, "song songs playlist audio")
        public static let recipes = Entry(38, "🍳", "Recipes", "tools-kitchen-2", .orange, .topic, "recipe cooking food cook meal")
        public static let travel = Entry(39, "✈️", "Travel", "plane", .cyan, .topic, "trip places vacation holiday destination")
        public static let art = Entry(40, "🎨", "Art", "palette", .pink, .topic, "artwork drawing painting illustration design")
        public static let films = Entry(84, "🎬", "Films", "movie", .indigo, .topic, "film movie movies cinema television show", isCommon: false)
        public static let news = Entry(85, "📰", "News", "news", .gray, .topic, "article politics events", isCommon: false)
        public static let code = Entry(86, "💻", "Code", "code", .indigo, .topic, "programming software developer", isCommon: false)
        public static let games = Entry(87, "🎮", "Games", "device-gamepad-2", .purple, .topic, "game gaming play", isCommon: false)
        public static let books = Entry(89, "📚", "Books", "books", .brown, .topic, "book novel literature", isCommon: false)
        public static let home = Entry(91, "🏠", "Home", "home", .teal, .topic, "house interior decor furniture", isCommon: false)

        public static let cat = Entry(41, "🐱", "Cat", "fluent-cat", .brown, .animal, "kitten kitty")
        public static let dog = Entry(42, "🐶", "Dog", "fluent-dog", .brown, .animal, "puppy doggo")
        public static let rabbit = Entry(43, "🐰", "Rabbit", "fluent-rabbit", .pink, .animal, "bunny")
        public static let fox = Entry(44, "🦊", "Fox", "fluent-fox", .orange, .animal, "")
        public static let bear = Entry(45, "🐻", "Bear", "fluent-bear", .brown, .animal, "")
        public static let panda = Entry(46, "🐼", "Panda", "fluent-panda", .gray, .animal, "")
        public static let frog = Entry(47, "🐸", "Frog", "fluent-frog", .green, .animal, "toad")
        public static let owl = Entry(48, "🦉", "Owl", "fluent-owl", .brown, .animal, "bird wise")
        public static let monkey = Entry(49, "🐵", "Monkey", "fluent-monkey", .brown, .animal, "ape")

        public static let sun = Entry(132, "☀️", "Sun", "sun", .yellow, .astrology, "self identity sign", isCommon: false)
        public static let moon = Entry(133, "🌙", "Moon", "moon", .indigo, .astrology, "emotions sign", isCommon: false)
        public static let rising = Entry(134, "🌅", "Rising", "sunrise", .orange, .astrology, "ascendant sign", isCommon: false)
        public static let retrograde = Entry(135, "🪐", "Retrograde", "planet", .purple, .astrology, "mercury planet planets chaos", isCommon: false)
        public static let manifest = Entry(136, "🔮", "Manifest", "crystal-ball", .purple, .astrology, "manifesting fortune wish future", isCommon: false)
        public static let earth = Entry(138, "🌍", "Earth", "world", .green, .astrology, "element grounded sign", isCommon: false)
        public static let air = Entry(139, "💨", "Air", "wind", .cyan, .astrology, "element wind sign", isCommon: false)
        public static let water = Entry(140, "💧", "Water", "droplet", .blue, .astrology, "element sign", isCommon: false)
        public static let fire = Entry(31, "🔥", "Fire", "flame", .orange, .approval, grade: 3, "hot lit hype flame element sign")
    }

    /// Every entry, by meaning in the order of `ReactionMeaning`; approval and
    /// disapproval from the weakest grade to the strongest. The first five numbers are
    /// the standard reactions.
    public static let entries: [Entry] = [
        // Approval
        .nice,
        .like,
        Entry(30, "👏", "Applause", "award", .orange, .approval, grade: 2, "clap clapping bravo well done congratulations"),
        Entry(66, "🤝", "Agreed", "heart-handshake", .teal, .approval, grade: 2, "agree same deal handshake", isCommon: false),
        Entry(67, "🫡", "Respect", "medal", .brown, .approval, grade: 2, "salute honor honour", isCommon: false),
        .love,
        .fire,
        Entry(32, "💯", "100", "percentage-100", .red, .approval, grade: 3, "hundred exactly perfect true percent"),
        Entry(65, "😍", "Gorgeous", "mood-heart", .pink, .approval, grade: 3, "beautiful pretty stunning lovely", isCommon: false),
        .favorite,
        Entry(68, "🏆", "Winner", "trophy", .yellow, .approval, grade: 4, "champion trophy best first", isCommon: false),
        .treasure,

        // Disapproval
        .meh,
        Entry(69, "😴", "Boring", "zzz", .gray, .disapproval, grade: 1, "dull sleepy snooze yawn", isCommon: false),
        .dislike,
        .awful,
        .fThis,

        // Feelings
        .funny,
        .sad,
        .wow,
        .angry,
        Entry(15, "😬", "Cringe", "mood-nervous", .teal, .feeling, "awkward yikes embarrassing"),
        Entry(16, "🥰", "Cute", "mood-heart", .pink, .feeling, "adorable sweet aww wholesome"),
        Entry(17, "🤔", "Interesting", "brain", .purple, .feeling, "thinking hmm curious thought"),
        Entry(33, "🤯", "Mind Blown", "bolt", .purple, .feeling, "mindblown shocked insane exploding"),
        Entry(34, "🎉", "Celebrate", "confetti", .pink, .feeling, "party congratulations yay hooray tada"),
        Entry(35, "🙏", "Thanks", "heart-handshake", .teal, .feeling, "thank grateful gratitude pray please bless"),
        Entry(70, "😭", "Crying", "mood-cry", .blue, .feeling, "sob tears bawling", isCommon: false),
        Entry(71, "🥹", "Moved", "mood-smile-beam", .pink, .feeling, "touched touching heartwarming tearing", isCommon: false),
        Entry(72, "😱", "Scary", "ghost", .indigo, .feeling, "horror fear scream spooky creepy", isCommon: false),
        Entry(73, "🤤", "Tasty", "mood-tongue", .orange, .feeling, "delicious yum drool hungry", isCommon: false),
        Entry(74, "😌", "Calm", "yin-yang", .mint, .feeling, "relaxing peaceful soothing cozy cosy", isCommon: false),
        Entry(75, "💔", "Heartbreak", "heart-broken", .red, .feeling, "heartbroken breakup hurt broken", isCommon: false),
        Entry(76, "🕰️", "Nostalgia", "hourglass", .brown, .feeling, "nostalgic throwback retro memories old", isCommon: false),

        // Purposes
        .readLater,
        .watchLater,
        .reference,
        .inspiration,
        .toDo,
        .toBuy,
        Entry(23, "📤", "To Share", "share", .blue, .purpose, "send show forward"),
        .giftIdeas,
        Entry(78, "🎧", "Listen Later", "headphones", .purple, .purpose, "podcast audio queue", isCommon: false),
        Entry(79, "🧪", "To Try", "flask", .green, .purpose, "experiment test attempt", isCommon: false),

        // Verdicts
        Entry(24, "🎣", "Bait", "fish-hook", .teal, .verdict, "engagement clickbait ragebait rage hook", isCommon: false),
        Entry(25, "🤖", "Slop", "robot", .gray, .verdict, "ai generated spam bot", isCommon: false),
        Entry(26, "📢", "Ads", "ad", .orange, .verdict, "ad advertisement sponsored promo", isCommon: false),
        .receipts,
        .redFlag,
        .cursed,
        .clown,
        .cap,
        Entry(81, "🗑️", "Garbage", "trash", .gray, .verdict, "trash junk rubbish", isCommon: false),
        .iconic,

        // Topics
        .music,
        .recipes,
        .travel,
        .art,
        Entry(83, "📷", "Photos", "camera", .gray, .topic, "photo photography picture pictures", isCommon: false),
        .films,
        .news,
        .code,
        .games,
        Entry(88, "💼", "Work", "briefcase", .brown, .topic, "job career office", isCommon: false),
        .books,
        Entry(90, "👗", "Fashion", "shirt", .pink, .topic, "style outfit clothes clothing", isCommon: false),
        .home,
        Entry(92, "💪", "Fitness", "barbell", .red, .topic, "workout gym exercise health", isCommon: false),
        Entry(93, "💰", "Money", "coin", .yellow, .topic, "finance investing savings", isCommon: false),
        Entry(94, "🔬", "Science", "microscope", .green, .topic, "research study physics biology", isCommon: false),
        Entry(95, "⚽", "Sports", "ball-football", .green, .topic, "sport football soccer match", isCommon: false),
        Entry(96, "🌱", "Garden", "plant", .green, .topic, "plants gardening nature", isCommon: false),
        Entry(97, "💬", "Quotes", "quote", .blue, .topic, "quote saying words", isCommon: false),
        Entry(98, "😹", "Memes", "mood-xd", .yellow, .topic, "meme", isCommon: false),

        // Animals
        .cat,
        .dog,
        .rabbit,
        .fox,
        .bear,
        .panda,
        .frog,
        .owl,
        .monkey,
        Entry(50, "🦄", "Unicorn", "fluent-unicorn", .purple, .animal, "magic"),
        Entry(51, "🐐", "Goat", "fluent-goat", .gray, .animal, "greatest"),
        Entry(52, "🐍", "Snake", "fluent-snake", .green, .animal, "serpent"),
        Entry(99, "🦝", "Raccoon", "fluent-raccoon", .gray, .animal, "", isCommon: false),
        Entry(100, "🐺", "Wolf", "fluent-wolf", .gray, .animal, "", isCommon: false),
        Entry(101, "🦁", "Lion", "fluent-lion", .yellow, .animal, "", isCommon: false),
        Entry(102, "🐯", "Tiger", "fluent-tiger", .orange, .animal, "", isCommon: false),
        Entry(103, "🐧", "Penguin", "fluent-penguin", .indigo, .animal, "bird", isCommon: false),
        Entry(104, "🦈", "Shark", "fluent-shark", .blue, .animal, "", isCommon: false),
        Entry(105, "🐷", "Pig", "fluent-pig", .pink, .animal, "piglet", isCommon: false),
        Entry(106, "🐮", "Cow", "fluent-cow", .brown, .animal, "", isCommon: false),
        Entry(107, "🐴", "Horse", "fluent-horse", .brown, .animal, "pony", isCommon: false),
        Entry(108, "🐭", "Mouse", "fluent-mouse", .gray, .animal, "", isCommon: false),
        Entry(109, "🐹", "Hamster", "fluent-hamster", .orange, .animal, "", isCommon: false),
        Entry(110, "🐨", "Koala", "fluent-koala", .gray, .animal, "", isCommon: false),
        Entry(111, "🦥", "Sloth", "fluent-sloth", .brown, .animal, "slow lazy", isCommon: false),
        Entry(112, "🦦", "Otter", "fluent-otter", .brown, .animal, "", isCommon: false),
        Entry(113, "🦔", "Hedgehog", "fluent-hedgehog", .brown, .animal, "", isCommon: false),
        Entry(114, "🐝", "Bee", "fluent-bee", .yellow, .animal, "insect", isCommon: false),
        Entry(115, "🐢", "Turtle", "fluent-turtle", .green, .animal, "tortoise", isCommon: false),
        Entry(116, "🐙", "Octopus", "fluent-octopus", .purple, .animal, "", isCommon: false),
        Entry(117, "🐳", "Whale", "fluent-whale", .blue, .animal, "", isCommon: false),
        Entry(118, "🐬", "Dolphin", "fluent-dolphin", .cyan, .animal, "", isCommon: false),
        Entry(119, "🦆", "Duck", "fluent-duck", .green, .animal, "bird", isCommon: false),
        Entry(120, "🐔", "Chicken", "fluent-chicken", .red, .animal, "bird hen", isCommon: false),
        Entry(121, "🦇", "Bat", "fluent-bat", .indigo, .animal, "", isCommon: false),
        Entry(122, "🐀", "Rat", "fluent-rat", .gray, .animal, "", isCommon: false),
        Entry(123, "🦨", "Skunk", "fluent-skunk", .gray, .animal, "", isCommon: false),
        Entry(124, "🦖", "Dinosaur", "fluent-dinosaur", .green, .animal, "dino rex", isCommon: false),
        Entry(125, "🐉", "Dragon", "fluent-dragon", .red, .animal, "", isCommon: false),
        Entry(126, "🦀", "Crab", "fluent-crab", .red, .animal, "", isCommon: false),
        Entry(127, "🐑", "Sheep", "fluent-sheep", .gray, .animal, "lamb", isCommon: false),
        Entry(128, "🐘", "Elephant", "fluent-elephant", .gray, .animal, "", isCommon: false),
        Entry(129, "🐟", "Fish", "fluent-fish", .blue, .animal, "", isCommon: false),
        Entry(130, "🕷️", "Spider", "spider", .gray, .animal, "", isCommon: false),
        Entry(131, "🦌", "Deer", "deer", .brown, .animal, "", isCommon: false),

        // Astrology: the signs, each in the colour of its element, then the rest.
        Entry(53, "♈", "Aries", "zodiac-aries", .red, .astrology, "ram fire sign"),
        Entry(54, "♉", "Taurus", "zodiac-taurus", .green, .astrology, "bull earth sign"),
        Entry(55, "♊", "Gemini", "zodiac-gemini", .cyan, .astrology, "twins air sign"),
        Entry(56, "♋", "Cancer", "zodiac-cancer", .blue, .astrology, "crab water sign"),
        Entry(57, "♌", "Leo", "zodiac-leo", .red, .astrology, "lion fire sign"),
        Entry(58, "♍", "Virgo", "zodiac-virgo", .green, .astrology, "maiden earth sign"),
        Entry(59, "♎", "Libra", "zodiac-libra", .cyan, .astrology, "scales air sign"),
        Entry(60, "♏", "Scorpio", "zodiac-scorpio", .blue, .astrology, "scorpion water sign"),
        Entry(61, "♐", "Sagittarius", "zodiac-sagittarius", .red, .astrology, "archer fire sign"),
        Entry(62, "♑", "Capricorn", "zodiac-capricorn", .green, .astrology, "goat earth sign"),
        Entry(63, "♒", "Aquarius", "zodiac-aquarius", .cyan, .astrology, "bearer air sign"),
        Entry(64, "♓", "Pisces", "zodiac-pisces", .blue, .astrology, "fish water sign"),
        .sun,
        .moon,
        .rising,
        .retrograde,
        .manifest,
        Entry(137, "🌕", "Full Moon", "moon-stars", .yellow, .astrology, "lunar", isCommon: false),
        .earth,
        .air,
        .water,
        Entry(141, "🃏", "Tarot", "cards", .red, .astrology, "card cards reading", isCommon: false),
        Entry(142, "✨", "Aligned", "sparkles", .yellow, .astrology, "cosmic fate destiny sparkle", isCommon: false),
    ]

    /// The entries shown before any search, in the registry's order.
    public static let common: [Entry] = entries.filter(\.isCommon)

    private static let byNumber = Dictionary(entries.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
    private static let byIdentifier = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    /// The entry a number is written for; nil for a number no entry has, as one a
    /// later version gave out.
    public static func entry(numbered number: Int) -> Entry? {
        byNumber[number]
    }

    /// The entry with an identifier, or nil when there is none.
    public static func entry(identifiedBy identifier: ReactionID) -> Entry? {
        byIdentifier[identifier]
    }

    /// The entry a store's reaction is: the one with its identifier, while the
    /// reaction still has that entry's emoji and title. Nil for a reaction a person
    /// made or renamed, and for the record of an external reaction. The icon and a
    /// picture are how a reaction is drawn, and change nothing here.
    public static func entry(of reaction: Reaction) -> Entry? {
        guard !reaction.isExternal, let entry = byIdentifier[reaction.id],
              entry.reaction.emoji == reaction.emoji, Reaction.isSameTitle(entry.reaction.title, reaction.title)
        else { return nil }
        return entry
    }

    /// The entries found by `text`: those with a word beginning with each word of it,
    /// among their title, their keywords, their meaning's and their emoji. Those found
    /// by their title alone come first, and otherwise the registry's order is kept.
    /// Every entry for no words.
    public static func search(_ text: String) -> [Entry] {
        let sought = words(of: text)
        guard !sought.isEmpty else { return entries }
        func isFound(among words: [String]) -> Bool {
            sought.allSatisfy { word in words.contains { $0.hasPrefix(word) } }
        }
        let found = entries.filter { isFound(among: $0.searchWords) }
        return found.filter { isFound(among: $0.titleWords) } + found.filter { !isFound(among: $0.titleWords) }
    }

    /// The words of a text as a search compares them: in lower case, parted at
    /// whitespace, and an emoji without the mark that only says how it is drawn.
    static func words(of text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "\u{FE0F}", with: "")
            .split(whereSeparator: \.isWhitespace).map(String.init)
    }
}
