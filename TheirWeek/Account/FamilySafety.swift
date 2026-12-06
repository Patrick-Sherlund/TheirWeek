import SwiftUI

struct FamilySafety: View {
    @Environment(AppStore.self) private var store
    @State private var blocked: [String] = []
    @State private var recovery = "unavailable"
    @State private var busy = false
    @State private var selected: FamilyMember?
    var body: some View {
        Form {
            if store.role == "parent" {
                Section {
                    ForEach(store.members.filter { $0.id != store.accountID }) { member in
                        Button {
                            selected = member
                        } label: {
                            HStack {
                                FamilyMemberLabel(member: member)
                                Spacer(minLength: 8)
                                Text(blocked.contains(member.id) ? "Blocked" : "Allowed")
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.forward")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(member.pickerName(in: store.members) + ", " + member.role.capitalized)
                        .accessibilityValue(blocked.contains(member.id) ? "Blocked" : "Allowed")
                        .accessibilityHint("Shows options for alerts from this person.")
                        .accessibilityIdentifier("family-contact-" + member.id)
                    }
                } header: { Text("Family contact") } footer: {
                    Text("Blocking stops alerts from this person. Agreed custody dates stay available to both parents.")
                }
            } else if !blocked.isEmpty {
                Section("Blocked accounts") {
                    ForEach(Array(blocked.enumerated()),id:\.element) { index,id in
                        Button("Unblock account "+String(index+1)) { Task { await change(id,blocked:false) } }
                    }
                }
            }
            if recovery == "available" || recovery == "declined" {
                Section {
                    Button("Request account recovery") { Task { await requestRecovery() } }
                        .buttonStyle(PrimaryAction(.compact))
                } header: { Text("Co-parent seat") } footer: { Text("A verified recovery review is required before inviting a replacement co-parent.") }
            } else if recovery == "pending" {
                Text("Co-parent recovery is under review.")
            }
        }.navigationTitle("Family access").disabled(busy)
            .task { await reload() }
            .confirmationDialog("Change contact from this member?",isPresented:Binding(get:{selected != nil},set:{if !$0 { selected = nil }})) {
                if let member = selected {
                    Button(blocked.contains(member.id) ? "Unblock" : "Block alerts") {
                        Task { await change(member.id,blocked:!blocked.contains(member.id)) }
                    }
                }
            }
    }
    private func reload() async {
        guard let id = store.familyID else { return }
        do {
            blocked = try JSONDecoder().decode([String].self,from:await store.rpc("list_blocks",["p_family_id":id]))
            if store.role == "parent" {
                let data = try await store.rpc("parent_recovery_status",["p_family_id":id])
                recovery = (try JSONDecoder().decode([String:String].self,from:data))["status"] ?? "unavailable"
            }
        } catch { store.message = error.localizedDescription }
    }
    private func change(_ user: String, blocked: Bool) async {
        guard let family = store.familyID else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await store.rpc("block_member",["p_family_id":family,"p_user_id":user,"p_blocked":blocked])
            await reload()
        } catch { store.message = error.localizedDescription }
    }
    private func requestRecovery() async {
        guard let family = store.familyID else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await store.rpc("request_parent_recovery",["p_family_id":family])
            await reload()
        } catch { store.message = error.localizedDescription }
    }
}
