import Foundation
import Testing
@testable import WaveFlow

/// Portage de `DurationFormatTest` (Android).
struct DurationFormatTests {

    @Test func formatsAsMinutesAndSeconds() {
        #expect(formatDuration(0) == "0:00")
        #expect(formatDuration(9) == "0:09")
        #expect(formatDuration(75) == "1:15")
        #expect(formatDuration(599) == "9:59")
    }

    /// Le format bascule à partir d'une heure pleine, et les minutes passent
    /// alors sur deux chiffres — « 1:1:15 » se lirait mal.
    @Test func switchesToHoursAtAndBeyond3600() {
        #expect(formatDuration(3599) == "59:59")
        #expect(formatDuration(3600) == "1:00:00")
        #expect(formatDuration(3675) == "1:01:15")
        #expect(formatDuration(45296) == "12:34:56")
    }

    /// Les secondes viennent d'un tag ou d'un `CMTime` : elles peuvent être
    /// fractionnaires. La troncature, jamais l'arrondi — un morceau de 59,9 s
    /// n'affiche pas « 1:00 ».
    @Test func truncatesFractions() {
        #expect(formatDuration(59.9) == "0:59")
        #expect(formatDuration(0.4) == "0:00")
    }

    /// `AVPlayerItem.duration` vaut `indefinite` tant que l'item n'est pas
    /// chargé, et une durée négative n'a pas de sens : dans les deux cas
    /// l'affichage doit rester lisible plutôt que d'exploser.
    @Test func handlesInvalidDurations() {
        #expect(formatDuration(.infinity) == "0:00")
        #expect(formatDuration(.nan) == "0:00")
        #expect(formatDuration(-42) == "0:00")
    }

    /// Format volontairement POSIX : ni séparateur de milliers, ni chiffres
    /// localisés, quelle que soit la locale de l'appareil.
    @Test func staysInWesternArabicNumerals() {
        #expect(formatDuration(3675).allSatisfy { $0.isASCII })
    }

    @Test func formatsTotalDurationInMinutes() {
        #expect(formatTotalDuration(0) == "0 min")
        #expect(formatTotalDuration(59) == "0 min")
        #expect(formatTotalDuration(754) == "12 min")
        #expect(formatTotalDuration(3540) == "59 min")
    }

    @Test func formatsTotalDurationInHours() {
        #expect(formatTotalDuration(3600) == "1 h 00")
        #expect(formatTotalDuration(3660) == "1 h 01")
        #expect(formatTotalDuration(8640) == "2 h 24")
    }

    // MARK: - Temps restant

    /// Le restant s'écrit en négatif, avec le moins typographique.
    @Test func remainingIsNegative() {
        #expect(formatRemaining(duration: 245, position: 178) == "\u{2212}1:07")
        #expect(formatRemaining(duration: 245, position: 0) == "\u{2212}4:05")
    }

    /// La dernière seconde s'écrit « 0:00 », jamais « −0:00 » ; une position
    /// qui dépasse la durée (le dernier tic) non plus.
    @Test func remainingEndsAtPlainZero() {
        #expect(formatRemaining(duration: 245, position: 244.5) == "0:00")
        #expect(formatRemaining(duration: 245, position: 300) == "0:00")
        #expect(formatRemaining(duration: .nan, position: 0) == "0:00")
    }

    // MARK: - Durée dite

    @Test func spokenDurationNamesEachUnit() {
        #expect(spokenDuration(65) == "1 minute 5 secondes")
        #expect(spokenDuration(3725) == "1 heure 2 minutes 5 secondes")
        #expect(spokenDuration(7322) == "2 heures 2 minutes 2 secondes")
    }

    /// Zéro et un au singulier ; les unités nulles se taisent.
    @Test func spokenDurationIsSingularUpToOneAndSkipsZeroUnits() {
        #expect(spokenDuration(0) == "0 seconde")
        #expect(spokenDuration(1) == "1 seconde")
        #expect(spokenDuration(240) == "4 minutes")
        #expect(spokenDuration(3600) == "1 heure")
        #expect(spokenDuration(-3) == "0 seconde")
        #expect(spokenDuration(.infinity) == "0 seconde")
    }

    // MARK: - Position dite

    /// Ce que VoiceOver dit du grand sillage comme du mini-lecteur.
    @Test func spokenProgressSaysWhereThePlaybackIs() {
        #expect(spokenProgress(position: 65, duration: 180) == "1 minute 5 secondes sur 3 minutes")
        #expect(spokenProgress(position: 0, duration: 1) == "0 seconde sur 1 seconde")
    }

    /// Tant que le fichier ne donne pas sa durée, on le dit plutôt que de
    /// lire « sur 0 seconde ».
    @Test func spokenProgressWithoutDurationSaysSo() {
        #expect(spokenProgress(position: 12, duration: 0) == "Durée inconnue")
        #expect(spokenProgress(position: 12, duration: .nan) == "Durée inconnue")
        #expect(spokenProgress(position: 12, duration: .infinity) == "Durée inconnue")
    }

    /// Une durée qu'un `Int` ne tient pas, ou qui n'est pas un nombre, ne
    /// fait pas planter : `Int(_:)` le ferait. Celle d'un album du serveur
    /// aux durées aberrantes, cumulées en `TimeInterval`, en est une.
    @Test func totalDurationSurvivesInvalidAndHugeValues() {
        #expect(formatTotalDuration(.nan) == "0 min")
        #expect(formatTotalDuration(.infinity) == "0 min")
        #expect(formatTotalDuration(-.infinity) == "0 min")
        #expect(formatTotalDuration(-42) == "0 min")
        #expect(formatTotalDuration(Double(Int.max) * 4) == "9999 h 59")
    }

    /// Au-delà de 9 999 h 59 min 59 s, chaque écriture s'arrête là, au lieu
    /// de dix-neuf chiffres — ou d'un plantage.
    @Test func capsHugeDurationsEverywhere() {
        let huge = Double(Int.max) * 4
        #expect(formatDuration(huge) == "9999:59:59")
        #expect(formatDuration(1e300) == "9999:59:59")
        #expect(formatRemaining(duration: huge, position: 0) == "\u{2212}9999:59:59")
        #expect(spokenDuration(huge) == "9999 heures 59 minutes 59 secondes")
        #expect(spokenProgress(position: 0, duration: huge) == "0 seconde sur 9999 heures 59 minutes 59 secondes")
    }

    /// Juste sous le plafond, rien ne change ; au plafond, il s'écrit tel quel.
    @Test func leavesDurationsUpToTheCapUntouched() {
        #expect(formatDuration(TimeInterval(longestWrittenDuration)) == "9999:59:59")
        #expect(formatDuration(TimeInterval(longestWrittenDuration - 1)) == "9999:59:58")
        #expect(formatTotalDuration(TimeInterval(longestWrittenDuration - 60)) == "9999 h 58")
        #expect(spokenDuration(.nan) == "0 seconde")
    }
}
