import Foundation

// Les jetons de Sonic Editorial, la direction artistique commune de WaveFlow
// Android et iOS. La spec qui fait foi est celle d'Android
// (`docs/design/sonic-editorial.md` du dépôt waveflow-android) ; ce qu'iOS en
// adapte est dans `docs/design/sonic-editorial-ios.md`.
//
// Ce fichier ne dépend que de Foundation, à dessein : les valeurs
// hexadécimales, le calcul de contraste du WCAG et la teinte des pochettes de
// secours s'y testent sous Linux (`Tools/LinuxHarness`), sans simulateur. La
// couche SwiftUI (`SonicTheme.swift`) ne fait que les habiller en `Color`.
//
// Pourquoi des couleurs dynamiques fabriquées en code plutôt qu'un asset
// catalog : la valeur n'existe qu'à un endroit, lisible ici, et le test de
// contraste lit celle que l'app affiche. Avec un asset catalog, les tests
// devraient recopier les valeurs — ou parser le JSON d'Xcode — et rien
// n'empêcherait les deux de diverger. Deux exceptions, ce qu'iOS dessine sans
// nous : `AccentColor` (alertes, sélecteur de fichiers) et `LaunchCanvas`, le
// fond de l'écran de lancement. Elles restent dans le catalog, et un test
// (`SonicThemeTests`, sur le catalogue compilé) vérifie qu'elles égalent
// l'accent et la toile d'ici.

/// Une couleur sRGB, canaux entre 0 et 1.
nonisolated struct SonicRGB: Hashable, Sendable {

    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// `0xRRGGBB`, la forme sous laquelle la spec donne ses jetons.
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: alpha,
        )
    }

    /// Les canaux arrondis sur 8 bits, en `0xRRGGBB` (l'alpha n'y est pas).
    var hex: UInt32 {
        func byte(_ v: Double) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        return byte(red) << 16 | byte(green) << 8 | byte(blue)
    }

    /// La même couleur à une autre opacité.
    func opacity(_ alpha: Double) -> SonicRGB {
        SonicRGB(red: red, green: green, blue: blue, alpha: alpha)
    }

    /// La couleur vue posée sur [background] opaque : le mélange « source
    /// over » que fait l'écran. Sert à mesurer un voile (le `hairline`, la
    /// piste du sillage) et à lui donner un équivalent opaque quand
    /// l'utilisateur réduit la transparence.
    func over(_ background: SonicRGB) -> SonicRGB {
        SonicRGB(
            red: red * alpha + background.red * (1 - alpha),
            green: green * alpha + background.green * (1 - alpha),
            blue: blue * alpha + background.blue * (1 - alpha),
        )
    }

    /// La luminance relative du WCAG 2 : chaque canal ramené en lumière
    /// linéaire (la courbe du sRGB, IEC 61966-2-1), puis pondéré.
    var relativeLuminance: Double {
        func linear(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// Le rapport de contraste du WCAG 2 entre deux couleurs **opaques** ; un
    /// voile se compose d'abord sur son fond ([over]).
    static func contrast(_ a: SonicRGB, _ b: SonicRGB) -> Double {
        let lighter = max(a.relativeLuminance, b.relativeLuminance)
        let darker = min(a.relativeLuminance, b.relativeLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

/// Les jetons de couleur, nommés comme dans la spec.
nonisolated enum SonicToken: CaseIterable, Sendable {
    /// La page, ce qui défile.
    case canvas
    /// Ce qui se lève d'un cran (la barre du dock sur Android).
    case raised
    /// Une surface de contenu : une mise en avant, une pastille.
    case surface
    /// Ce qui flotte : feuilles, menus, dialogues — sur iOS, seulement ceux
    /// que l'app dessine elle-même (les natifs gardent leur verre).
    case floating
    /// Titres.
    case ink
    /// Seconde ligne, corps.
    case ink2
    /// Étiquettes, durées, icônes au repos. Jamais sur `floating` en sombre.
    case ink3
    /// L'action principale, ce qui est allumé. Ne décore jamais.
    case accent
    /// L'encre posée sur l'accent.
    case onAccent
    /// Un séparateur, au besoin : un voile de 8 %.
    case hairline
    /// La nappe de lumière par défaut, quand une pochette n'en donne pas.
    /// Absente des tableaux de la spec ; c'est le jeton `atmosphere` de
    /// `SonicColors.kt` (Android), repris tel quel.
    case atmosphere
}

/// Une apparence de Sonic Editorial : la sombre (la direction principale) ou
/// la claire (un vrai mode, pas une inversion).
nonisolated struct SonicPalette: Sendable {

    let canvas: SonicRGB
    let raised: SonicRGB
    let surface: SonicRGB
    let floating: SonicRGB
    let ink: SonicRGB
    let ink2: SonicRGB
    let ink3: SonicRGB
    let accent: SonicRGB
    let onAccent: SonicRGB
    let hairline: SonicRGB
    let atmosphere: SonicRGB

    /// Le fond d'une action de balayage destructive, sous le libellé blanc
    /// qu'iOS lui impose dans les deux apparences. Hors des jetons : la spec
    /// d'Android n'a pas de rouge.
    static let destructiveUnderWhite = SonicRGB(hex: 0xC62828)

    /// L'opacité de la toile posée sur une pochette sous le W de la marque. Le
    /// W y garde 3:1 quelle que soit l'image ; les 45 % d'Android le laissent
    /// disparaître sur une pochette noire en clair, blanche en sombre.
    static let artworkVeil = 0.85

    subscript(token: SonicToken) -> SonicRGB {
        switch token {
        case .canvas: canvas
        case .raised: raised
        case .surface: surface
        case .floating: floating
        case .ink: ink
        case .ink2: ink2
        case .ink3: ink3
        case .accent: accent
        case .onAccent: onAccent
        case .hairline: hairline
        case .atmosphere: atmosphere
        }
    }

    /// Le sombre : le gris très légèrement vert-bleu de l'eau profonde, et
    /// l'émeraude vive.
    static let dark = SonicPalette(
        canvas: SonicRGB(hex: 0x0B1214),
        raised: SonicRGB(hex: 0x142023),
        surface: SonicRGB(hex: 0x1A282B),
        floating: SonicRGB(hex: 0x22333A),
        ink: SonicRGB(hex: 0xF1F6F4),
        ink2: SonicRGB(hex: 0xA4B3B4),
        ink3: SonicRGB(hex: 0x8A9C9E),
        accent: SonicRGB(hex: 0x20D39B),
        onAccent: SonicRGB(hex: 0x06231A),
        hairline: SonicRGB(hex: 0xFFFFFF, alpha: 0.08),
        atmosphere: SonicRGB(hex: 0x123A2E),
    )

    /// Le clair : un blanc cassé neutre, une menthe pour les surfaces,
    /// l'émeraude au palier 700 — l'encre blanche y tient un libellé de bouton.
    static let light = SonicPalette(
        canvas: SonicRGB(hex: 0xF5F6F2),
        raised: SonicRGB(hex: 0xFFFFFF),
        surface: SonicRGB(hex: 0xE4EEE9),
        floating: SonicRGB(hex: 0xFFFFFF),
        ink: SonicRGB(hex: 0x142023),
        ink2: SonicRGB(hex: 0x46585B),
        ink3: SonicRGB(hex: 0x586A6D),
        accent: SonicRGB(hex: 0x047857),
        onAccent: SonicRGB(hex: 0xFFFFFF),
        hairline: SonicRGB(hex: 0x142023, alpha: 0.08),
        atmosphere: SonicRGB(hex: 0xCDE9DB),
    )

    static func of(dark: Bool) -> SonicPalette { dark ? .dark : .light }
}

// MARK: - Formes, espace, mouvement

/// Les rayons de la spec : plus l'objet est grand, plus son rayon l'est, sans
/// jamais l'arrondir en galet. En points iOS, à raison d'un point pour un dp.
/// Les actions (pilules, disques) et les artistes sont des formes pleines,
/// `Capsule` et `Circle` : ils n'ont pas de rayon.
nonisolated enum SonicRadius {
    /// Une pochette de 40 à 56 pt dans une ligne.
    static let thumbnail = 6.0
    /// Une pochette de grille, de carrousel.
    static let tile = 10.0
    /// Une surface de contenu : une mise en avant, le mini-lecteur.
    static let surface = 14.0
    /// La grande pochette : le lecteur, l'en-tête d'album.
    static let cover = 16.0
}

/// L'espace : une grille de 4 pt.
nonisolated enum SonicSpacing {
    static let grid = 4.0
    /// Gouttière des pages sous 400 pt de large…
    static let gutter = 20.0
    /// … et au-delà.
    static let wideGutter = 24.0
    /// La largeur à partir de laquelle la gouttière s'élargit.
    static let wideGutterThreshold = 400.0
    /// Entre deux sections.
    static let sectionGap = 32.0
    /// Dans une section, entre deux blocs.
    static let inSection = 12.0
    /// La cible minimale d'un contrôle. 44 pt, celle de la HIG d'Apple, là où
    /// Android en demande 48 dp (voir la spec iOS).
    static let minTarget = 44.0
    /// Le bouton de lecture du lecteur.
    static let playerPlayButton = 72.0
    /// La hauteur d'une ligne de liste, et sa vignette.
    static let rowHeight = 56.0
    static let rowThumbnail = 44.0

    /// La gouttière d'une page de [width] pt.
    static func gutter(forWidth width: Double) -> Double {
        width < wideGutterThreshold ? gutter : wideGutter
    }
}

/// Le mouvement : une seule courbe, trois durées. Ni ressort, ni rebond.
nonisolated enum SonicMotion {
    /// `cubic-bezier(0.22, 1, 0.36, 1)` : un départ vif, une arrivée douce —
    /// la courbe du bureau, reprise telle quelle.
    static let curve = (x1: 0.22, y1: 1.0, x2: 0.36, y2: 1.0)
    /// Un ton, une couleur — un fondu, gardé sous « Réduire les animations ».
    static let tone = 0.18
    /// Une forme, une position — supprimée sous « Réduire les animations ».
    static let shape = 0.32
    /// Une lumière qui s'allume — un fondu, gardé.
    static let light = 0.9
    /// Un bouton sous le doigt s'enfonce à 96 %.
    static let pressedScale = 0.96
    /// La grande pochette recule en pause.
    static let pausedCoverScale = 0.92
}

// MARK: - Ce qui se tire d'un nom

/// Ce que les visages de repli (pochette absente, artiste sans image) tirent
/// d'un identifiant stable.
nonisolated enum SonicSeed {

    /// Le `hashCode` de `java.lang.String`, recopié : `31·h + c` sur les unités
    /// UTF-16 de la chaîne, en entier 32 bits qui déborde.
    ///
    /// Ni `hashValue` ni `Hasher` : Swift les ensemence au hasard à chaque
    /// lancement, et la pochette de secours d'un album changerait de couleur
    /// d'une ouverture à l'autre. Celui de Java est défini par la chaîne
    /// seule, et c'est celui d'Android (`fallbackTint`, `artistTint`) : un
    /// album sans pochette a la même teinte sur les deux téléphones.
    static func javaHash(_ string: String) -> Int32 {
        var hash: Int32 = 0
        for unit in string.utf16 {
            hash = hash &* 31 &+ Int32(unit)
        }
        return hash
    }

    /// La teinte, en degrés, tirée de [seed].
    static func hue(_ seed: String) -> Int {
        let remainder = Int(javaHash(seed)) % 360
        return (remainder + 360) % 360
    }

    /// La teinte du fond d'un repli : une teinte tirée de [seed], à une
    /// clarté et une vivacité fixes — sombre en sombre, pâle en clair — pour
    /// que l'onde d'une pochette ou les initiales d'un artiste s'y lisent dans
    /// les deux apparences. Mêmes constantes qu'Android.
    static func tint(_ seed: String, dark: Bool) -> SonicRGB {
        tint(hue: hue(seed), dark: dark)
    }

    /// La teinte d'un repli pour un angle donné — ce que [tint] tire d'une
    /// graine. Séparée pour que les tests parcourent toutes les teintes.
    static func tint(hue: Int, dark: Bool) -> SonicRGB {
        oklch(
            l: dark ? 0.36 : 0.88,
            c: dark ? 0.06 : 0.05,
            h: Double(hue),
        )
    }

    /// Le haut du dégradé d'une pochette de secours : la teinte, un rien plus
    /// claire en sombre, plus sombre en clair — 8 % de blanc ou de noir. Un
    /// relief, pas un effet (`fallbackTint` et son dégradé, côté Android).
    static func tintTop(_ seed: String, dark: Bool) -> SonicRGB {
        tint(seed, dark: dark)
            .opacity(1 - 0.08)
            .over(SonicRGB(hex: dark ? 0xFFFFFF : 0x000000))
    }

    /// L'encre de l'onde sur une pochette de secours : blanc à 55 % en
    /// sombre, noir à 28 % en clair, comme sur Android.
    static func waveInk(dark: Bool) -> SonicRGB {
        dark ? SonicRGB(hex: 0xFFFFFF, alpha: 0.55) : SonicRGB(hex: 0x000000, alpha: 0.28)
    }

    /// Les initiales d'un artiste : la première lettre de ses deux premiers
    /// mots, en capitales. « ? » pour l'artiste inconnu, plutôt que « AI ».
    static func initials(_ name: String) -> String {
        // Le même libellé que celui que les écrans affichent pour un artiste
        // sans tag : lu à sa source plutôt que recopié.
        let unknown = String?.none.orUnknownArtist
        guard let name = name.nonBlank, name != unknown else { return "?" }
        let words = name
            .split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" })
            .filter { word in word.first.map { $0.isLetter || $0.isNumber } ?? false }
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? name.prefix(1).uppercased() : letters.joined()
    }

    /// La couleur sRGB de `oklch(l c h)`, chaque canal ramené dans la gamme.
    /// Les matrices sont celles d'OKLab (Björn Ottosson, 2020), comme dans
    /// `Oklch.kt` côté Android.
    static func oklch(l: Double, c: Double, h: Double) -> SonicRGB {
        let rad = h * .pi / 180
        let a = c * cos(rad)
        let b = c * sin(rad)
        let l3 = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m3 = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s3 = pow(l - 0.0894841775 * a - 1.291485548 * b, 3)
        func gamma(_ v: Double) -> Double {
            let v = min(max(v, 0), 1)
            return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return SonicRGB(
            red: gamma(4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3),
            green: gamma(-1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3),
            blue: gamma(-0.0041960863 * l3 - 0.7034186147 * m3 + 1.707614701 * s3),
        )
    }
}
