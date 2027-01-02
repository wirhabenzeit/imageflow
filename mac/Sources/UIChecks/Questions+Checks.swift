// What tests and window checks read of the panes and sheets, and how they press their controls. It is no module of the app: the tests of the package have it as ImageFlowUIChecks, and the app
// compiles these files into itself, but not into a release (mac/Config/Release.xcconfig).
#if !IMAGEFLOW_RELEASE
import ImageFlowSync
import ImageFlowUI

public extension ConflictSheetState {
    var texts: [String] {
        var result = [words.title, words.origin, words.explanation]
        if words.canMerge {
            for conflict in choices.divergence.conflicts {
                result.append(location(of: conflict))
                if let badge = conflict.badge { result.append(badge) }
            }
        }
        if !words.versions.isEmpty { result.append("Keep Both goes on with:") }
        return result.filter { !$0.isEmpty }
    }

    var buttonTitles: [String] {
        var titles: [String] = []
        if words.canMerge {
            titles += [platform.keepThisEverywhere, platform.useOtherEverywhere]
            for conflict in choices.divergence.conflicts {
                titles.append(platform.capitalizedDeviceName + ": " + summary(conflict, .local))
                titles.append(platform.otherSide + ": " + summary(conflict, .remote))
            }
            titles.append(platform.keepsBackup)
            titles += ["Keep Both", "Cancel", "Merge & Sync"]
        } else {
            titles += ["Cancel", "Keep Both"]
        }
        return titles
    }

    var chosenTitles: [String] {
        var titles: [String] = []
        if words.canMerge {
            if choices.everywhere == .local { titles.append(platform.keepThisEverywhere) }
            if choices.everywhere == .remote { titles.append(platform.useOtherEverywhere) }
            for conflict in choices.divergence.conflicts {
                if choices.sides[conflict.id] == .local { titles.append(platform.capitalizedDeviceName + ": " + summary(conflict, .local)) }
                if choices.sides[conflict.id] == .remote { titles.append(platform.otherSide + ": " + summary(conflict, .remote)) }
            }
            if choices.keepsCopy { titles.append(platform.keepsBackup) }
        }
        return titles
    }

    @discardableResult
    func press(title: String) -> Bool {
        switch title {
        case platform.keepThisEverywhere: chooseEverywhere(.local); return true
        case platform.useOtherEverywhere: chooseEverywhere(.remote); return true
        case platform.keepsBackup: choices.keepsCopy.toggle(); return true
        case "Merge & Sync" where words.canMerge: merge(); return true
        case "Keep Both": keepBoth(); return true
        case "Cancel": cancel(); return true
        default:
            for conflict in choices.divergence.conflicts {
                if title == platform.capitalizedDeviceName + ": " + summary(conflict, .local) { choose(.local, for: conflict.id); return true }
                if title == platform.otherSide + ": " + summary(conflict, .remote) { choose(.remote, for: conflict.id); return true }
            }
            return false
        }
    }
}

public extension BookTrustState {
    var texts: [String] { [Self.message, Self.intro + "\n" + origins.joined(separator: "\n") + "\n\n" + Self.caution] }
    var buttonTitles: [String] { [Self.trustButton, Self.declineButton] }

    @discardableResult
    func press(title: String) -> Bool {
        switch title {
        case Self.trustButton: trust(); return true
        case Self.declineButton: decline(); return true
        default: return false
        }
    }
}

public extension PackageInstallationState {
    var texts: [String] { [Self.message] + (isAskedAgain ? [Self.missing] : []) + [Self.intro, command, Self.hint] }
    var buttonTitles: [String] { ["Copy Command", "Choose Folder…", "Cancel", "Rebuild"] }

    @discardableResult
    func press(title: String) -> Bool {
        switch title {
        case "Copy Command": copy(); return true
        case "Choose Folder…": answer(.choose); return true
        case "Cancel": answer(.cancel); return true
        case "Rebuild": answer(.rebuild); return true
        default: return false
        }
    }
}

public extension ConversionQuestionState {
    var texts: [String] { [message, detail, aboutCopy] }
    var buttonTitles: [String] { answers.map(\.rawValue) }

    @discardableResult
    func press(title: String) -> Bool {
        guard let answer = Answer(rawValue: title), answers.contains(answer) else { return false }
        self.answer(answer)
        return true
    }
}
#endif
