import SwiftUI
#if canImport(LumichatCore)
import LumichatCore
#endif

/// Plný výběr modelu z API: při otevření se seznam (pro OpenRouter) sám načte,
/// jde v něm hledat a hvězdičkou označit oblíbené. Slouží chatu i Nastavení.
/// Poskytovatel se vybírá segmentem nahoře v popupu – seznam modelů pod ním je vždy
/// jen pro zvoleného poskytovatele a výběr modelu rovnou aplikuje i jeho.
struct ModelPickerView: View {
    let provider: ProviderKind
    let currentProvider: ProviderKind
    let currentModel: String
    let onSelect: (AIModel, ProviderKind) -> Void

    private var effectiveProvider: ProviderKind { viewModel.modelPickerProvider }

    @Environment(ChatViewModel.self) private var viewModel
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    private var providerBinding: Binding<ProviderKind> {
        Binding(get: { viewModel.modelPickerProvider }, set: { viewModel.modelPickerProvider = $0 })
    }

    private var searchBinding: Binding<String> {
        Binding(get: { viewModel.modelPickerSearch }, set: { viewModel.modelPickerSearch = $0 })
    }

    private func filtered(_ models: [AIModel]) -> [AIModel] {
        let query = viewModel.modelPickerSearch.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return models }
        return models.filter {
            $0.id.lowercased().contains(query) || $0.name.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Poskytovatel a model").font(.headline)
                Spacer()
                if effectiveProvider == .openRouter {
                    Button {
                        viewModel.loadOpenRouterModels()
                    } label: {
                        if viewModel.isLoadingModels {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.borderless)
                    .help("Načíst aktuální seznam z OpenRouter API")
                    .accessibilityLabel("Obnovit seznam modelů")
                    .disabled(viewModel.isLoadingModels)
                }
                Button("Zrušit") { dismiss() }
            }
            .padding(12)

            Picker("Poskytovatel", selection: providerBinding) {
                Text("DeepSeek").tag(ProviderKind.deepSeek)
                Text("OpenRouter").tag(ProviderKind.openRouter)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .help("Modely se načítají od zvoleného poskytovatele")
            .accessibilityLabel("Poskytovatel")

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Hledat podle názvu nebo ID (např. muse, claude, llama)", text: searchBinding)
                    .textFieldStyle(.plain)
            }
            .padding(7)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider()

            content
        }
        .frame(width: 540, height: 580)
        .onAppear {
            viewModel.modelPickerSearch = ""
            viewModel.modelPickerProvider = provider
            if provider == .openRouter && viewModel.openRouterModelsCache.isEmpty {
                viewModel.loadOpenRouterModels()
            }
        }
        .onChange(of: viewModel.modelPickerProvider) { _, newProvider in
            if newProvider == .openRouter && viewModel.openRouterModelsCache.isEmpty {
                viewModel.loadOpenRouterModels()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        let favorites = filtered(viewModel.favoriteModels(for: effectiveProvider))
        let all = filtered(viewModel.models(for: effectiveProvider))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if viewModel.isLoadingModels && all.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Načítám modely z \(effectiveProvider.displayName)…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else if all.isEmpty && favorites.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                        Text("Nic neodpovídá hledání.")
                            .foregroundStyle(.secondary)
                        if effectiveProvider == .openRouter {
                            Button("Zkusit načíst znovu") { viewModel.loadOpenRouterModels() }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else {
                    if !favorites.isEmpty {
                        section(title: "Oblíbené", models: favorites)
                    }
                    section(title: "Všechny modely (\(all.count))", models: all)
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func section(title: String, models: [AIModel]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
            ForEach(models) { model in
                row(model)
            }
        }
    }

    private func row(_ model: AIModel) -> some View {
        HStack(spacing: 8) {
            Button {
                onSelect(model, effectiveProvider)
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.name).lineLimit(1)
                        if model.name != model.id {
                            Text(model.id)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if model.id == currentModel && effectiveProvider == currentProvider {
                        Image(systemName: "checkmark").foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                settings.toggleFavorite(provider: effectiveProvider, model: model.id)
            } label: {
                Image(systemName: settings.isFavorite(provider: effectiveProvider, model: model.id) ? "star.fill" : "star")
                    .foregroundStyle(settings.isFavorite(provider: effectiveProvider, model: model.id) ? Color.yellow : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help("Přidat/odebrat oblíbený model")
            .accessibilityLabel("Přidat nebo odebrat oblíbený model")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            model.id == currentModel && effectiveProvider == currentProvider
                ? Color.accentColor.opacity(0.12)
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 7)
        )
    }
}
