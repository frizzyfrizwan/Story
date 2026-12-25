import SwiftUI

/// The "Me" card: details Folio types into forms. Stays on this phone.
struct MeProfileView: View {
    @Environment(MeProfileStore.self) private var me
    @Environment(SignatureStore.self) private var signatures
    @Environment(\.dismiss) private var dismiss

    @State private var draft = MeProfile()
    @State private var loaded = false
    @State private var confirmErase = false

    var body: some View {
        Form {
            Section {
                TextField("Full name", text: $draft.fullName)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
            } header: {
                Text("You")
            } footer: {
                Text("Folio uses these to fill in forms. They stay on this device and are never sent anywhere.")
            }

            Section("Contact") {
                TextField("Email", text: $draft.email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Phone", text: $draft.phone)
                    .textContentType(.telephoneNumber)
                    .keyboardType(.phonePad)
            }

            Section("Address") {
                TextField("Street", text: $draft.street)
                    .textContentType(.fullStreetAddress)
                TextField("City", text: $draft.city)
                    .textContentType(.addressCity)
                HStack {
                    TextField("State", text: $draft.state)
                        .textContentType(.addressState)
                    TextField("ZIP code", text: $draft.postalCode)
                        .textContentType(.postalCode)
                        .keyboardType(.numbersAndPunctuation)
                }
                TextField("Country", text: $draft.country)
                    .textContentType(.countryName)
            }

            Section("Also on some forms") {
                TextField("Date of birth (MM/DD/YYYY)", text: $draft.dateOfBirth)
                    .keyboardType(.numbersAndPunctuation)
                TextField("Company", text: $draft.company)
                    .textContentType(.organizationName)
                TextField("Job title", text: $draft.jobTitle)
                    .textContentType(.jobTitle)
            }

            if !signatures.signatures.isEmpty {
                Section {
                    Picker("Signature", selection: Binding(
                        get: { me.defaultSignatureID },
                        set: { me.defaultSignatureID = $0 }
                    )) {
                        Text("Automatic").tag(UUID?.none)
                        ForEach(signatures.signatures) { signature in
                            Text(signature.label).tag(Optional(signature.id))
                        }
                    }
                    Picker("Initials", selection: Binding(
                        get: { me.defaultInitialsID },
                        set: { me.defaultInitialsID = $0 }
                    )) {
                        Text("Typed from my name").tag(UUID?.none)
                        ForEach(signatures.signatures) { signature in
                            Text(signature.label).tag(Optional(signature.id))
                        }
                    }
                } header: {
                    Text("Signing")
                } footer: {
                    Text("Add more signatures from Sign in any document.")
                }
            }

            if !me.profile.isEmpty {
                Section {
                    Button("Erase my details", role: .destructive) { confirmErase = true }
                }
            }
        }
        .navigationTitle("My details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    me.save(draft)
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
        .confirmationDialog("Erase your details from Folio?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Erase", role: .destructive) {
                me.clear()
                draft = MeProfile()
            }
        }
        .onAppear {
            guard !loaded else { return }
            draft = me.profile
            loaded = true
        }
        .onDisappear {
            if draft != me.profile, !(draft.isEmpty && me.profile.isEmpty) { me.save(draft) }
        }
    }
}
