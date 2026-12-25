import SwiftUI

struct AdvisorView: View {
    @ObservedObject var state: AppState
    private var l: L10n { state.l10n }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    state.analyzeRisksWithAI()
                } label: {
                    Label(l.t("حلّل وضع الجهاز", "Analyze this Mac"), systemImage: "wand.and.stars")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(state.isAskingAI)

                Spacer()

                if state.isAskingAI {
                    Button(l.t("إيقاف", "Stop")) {
                        state.cancelAIRequest()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if !state.chatMessages.isEmpty {
                    Button {
                        state.clearChat()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(l.t("مسح المحادثة", "Clear chat"))
                }

                Button {
                    state.showAISettings.toggle()
                } label: {
                    Label(state.hasAIKey ? (state.aiProvider.displayName.components(separatedBy: " ").first ?? "API") : l.t("ربط نموذج", "Setup AI"), systemImage: "key.fill")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 18)

            // Only show settings when explicitly opened (never vanishes mid-typing!)
            if state.showAISettings {
                aiSettingsCard
                    .padding(.horizontal, 18)
            }

            if let err = state.aiError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.critical)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if state.chatMessages.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Label(l.t("مستشار سحابي للقراءة فقط", "A read-only cloud advisor"), systemImage: "lock.shield")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(l.t(
                                    "يرسل إلى المزوّد الذي تختاره ملخصًا عن الذاكرة والقرص وسيرفرات MCP وأهداف التنظيف، ليقيّم مخاطر الحذف. لا يرسل أسماء مشاريعك ولا يحذف شيئًا.",
                                    "Sends a summary of memory, disk, MCP servers and cleanup targets to the provider you choose, to judge what is safe to delete. It never sends project names and never deletes anything."
                                ))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            
                        } else {
                            ForEach(state.chatMessages) { msg in
                                HStack {
                                    if msg.isUser { Spacer(minLength: 36) }
                                    Text(msg.text)
                                        .font(.system(size: 12))
                                        .textSelection(.enabled)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(
                                            msg.isUser ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 10)
                                        )
                                    if !msg.isUser { Spacer(minLength: 20) }
                                }
                                .id(msg.id)
                            }
                        }

                        if state.isAskingAI {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(l.t("يحلّل…", "Analyzing…"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .id("loading")
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 4)
                }
                .onChange(of: state.chatMessages.count) { _ in
                    if let last = state.chatMessages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(l.t("اسأل عن مخاطر الحذف أو ضغط الذاكرة…", "Ask about deletion risk or memory pressure…"), text: $state.chatInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit { state.sendChat() }

                Button {
                    state.sendChat()
                } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 12))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(state.isAskingAI || state.chatInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 10)
        }
    }

    private var aiSettingsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker(l.t("المزود", "Provider"), selection: Binding(
                get: { state.aiProvider },
                set: { state.selectAIProvider($0) }
            )) {
                ForEach(AIProvider.allCases) { p in
                    Text(p.displayName).tag(p)
                }
            }
            .font(.system(size: 12))

            SecureField(l.t("مفتاح API (يُحفظ في Keychain)", "API Key (stored in Keychain)"), text: $state.aiAPIKey)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .environment(\.layoutDirection, .leftToRight)

            TextField(l.t("اسم النموذج", "Model ID"), text: $state.aiModel)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .environment(\.layoutDirection, .leftToRight)

            if state.aiProvider == .openai {
                TextField(l.t("رابط HTTPS اختياري (OpenRouter / Proxy)", "Optional HTTPS Base URL"), text: $state.aiBaseURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .environment(\.layoutDirection, .leftToRight)
            }

            HStack {
                Button {
                    state.testAIConnection()
                } label: {
                    if state.isTestingAI {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(l.t("اختبر الاتصال", "Test"))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.isTestingAI || !state.hasAIKey)

                Spacer()

                Button(l.t("حفظ", "Save")) {
                    state.saveAISettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}
