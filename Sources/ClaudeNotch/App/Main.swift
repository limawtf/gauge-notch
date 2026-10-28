import SwiftUI
import AppKit

/// Ponto de entrada. Antes de subir o app-agente (notch + hotzone), intercepta o modo de
/// verificacao headless `--snapshot`: renderiza o PanelView num PNG e encerra, sem abrir
/// nenhuma janela. Fora desse modo, segue o boot normal do SwiftUI App.
@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--debug-antigravity") {
            Task {
                let snapshot = await AntigravityUsageProvider().fetchUsage()
                print("state=\(snapshot.state) quotas=\(snapshot.quotas.count) maxUsage=\(snapshot.worstPct)")
                let collapsed = QuotaPresentation.visible(snapshot.quotas, expanded: false)
                print("collapsed shown=\(collapsed.shown.count) hidden=\(collapsed.hiddenCount)")
                for quota in collapsed.shown {
                    print("  \(quota.utilizationPct)%  \(quota.label)")
                }
                let expanded = QuotaPresentation.visible(snapshot.quotas, expanded: true)
                print("expanded shown=\(expanded.shown.count) hidden=\(expanded.hiddenCount)")
                for quota in expanded.shown {
                    print("  \(quota.utilizationPct)%  \(quota.label)")
                }
                exit(snapshot.state == .ok ? EXIT_SUCCESS : EXIT_FAILURE)
            }
            RunLoop.main.run()
            return
        }
        if CommandLine.arguments.contains("--debug-grok") {
            Task {
                let snapshot = await GrokUsageProvider().fetchUsage()
                print("state=\(snapshot.state) plan=\(snapshot.planLabel) account=\(snapshot.accountLabel ?? "-") quotas=\(snapshot.quotas.count) maxUsage=\(snapshot.worstPct)")
                for quota in snapshot.quotas {
                    print("  \(quota.utilizationPct)%  \(quota.label)")
                }
                if let stale = snapshot.stale { print("stale=\(stale)") }
                exit(snapshot.state == .ok ? EXIT_SUCCESS : EXIT_FAILURE)
            }
            RunLoop.main.run()
            return
        }
        if CommandLine.arguments.contains("--debug-kimi") {
            Task {
                let snapshot = await KimiUsageProvider().fetchUsage()
                print("state=\(snapshot.state) plan=\(snapshot.planLabel) account=\(snapshot.accountLabel ?? "-") quotas=\(snapshot.quotas.count) maxUsage=\(snapshot.worstPct)")
                for quota in snapshot.quotas {
                    print("  \(quota.utilizationPct)%  \(quota.label)  reset=\(quota.resetsAt.map { "\($0)" } ?? "-")")
                }
                if let stale = snapshot.stale { print("stale=\(stale)") }
                exit(snapshot.state == .ok ? EXIT_SUCCESS : EXIT_FAILURE)
            }
            RunLoop.main.run()
            return
        }
        if CommandLine.arguments.contains("--debug-codex") {
            Task {
                let snapshot = await CodexUsageProvider().fetchUsage()
                print("state=\(snapshot.state) plan=\(snapshot.planLabel) account=\(snapshot.accountLabel ?? "-") quotas=\(snapshot.quotas.count) maxUsage=\(snapshot.worstPct)")
                for quota in snapshot.quotas {
                    print("  \(quota.utilizationPct)%  \(quota.label)")
                }
                if let stale = snapshot.stale { print("stale=\(stale)") }
                exit(snapshot.state == .ok ? EXIT_SUCCESS : EXIT_FAILURE)
            }
            RunLoop.main.run()
            return
        }
        // Dump de debug da pagina Consumo (nao abre janela, imprime e sai). Fica ANTES do
        // snapshot: e' so leitura de disco + ccusage, nada de UI.
        if CommandLine.arguments.contains("--debug-agents") {
            _ = AgentsDebugDump.runIfRequested() // chama exit()
            return
        }
        if CommandLine.arguments.contains("--snapshot") {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited) // headless: nada aparece na tela
            MainActor.assumeIsolated {
                _ = SnapshotRenderer.runIfRequested() // renderiza e chama exit()
            }
            return
        }
        ClaudeNotchApp.main()
    }
}
