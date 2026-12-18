import SwiftUI

/// Picks the dictation language; shared by the onboarding and the settings.
struct LanguagePicker: View {
    let model: AppModel
    var label: LocalizedStringKey = "Langue"

    var body: some View {
        Picker(label, selection: Bindable(model.settings).language) {
            ForEach(DictationLanguage.pickerEntries, id: \.code) { entry in
                Text(entry.name).tag(entry.code)
            }
        }
        // The review prompt names the language: the waiting process is stale.
        .onChange(of: model.settings.language) { model.settingsChanged() }
    }
}
