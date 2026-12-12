import Foundation
import Testing
@testable import ClaudeNotch

@Suite("Kimi usage provider")
struct KimiUsageProviderTests {
    @Test("plano novo: 5h + mensal code/total, sem semanal")
    func parseNewPlan() throws {
        let payload = """
        {
          "limits": [{"window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                      "detail": {"limit": "100", "used": "48", "remaining": "52",
                                 "resetTime": "2026-10-29T00:06:29.265704Z"}}],
          "usages": {
            "limit_5h": {"used_ratio": 0.4818, "reset_time": "2026-10-29T00:06:28Z"},
            "limit_month_total": {"used_ratio": 0.0594, "reset_time": "2026-11-29T00:00:00Z"},
            "limit_month_code": {"used_ratio": 0.0594, "reset_time": "2026-11-29T00:00:00Z"}
          }
        }
        """
        let snapshot = try KimiUsageProvider.parseUsages(Data(payload.utf8), fetchedAt: nil)
        #expect(snapshot.id == .kimi)
        #expect(snapshot.state == .ok)
        #expect(snapshot.quotas.map(\.id) == ["5h", "month-code", "month-total"])
        #expect(snapshot.quotas.map(\.utilizationPct) == [48, 6, 6])
        #expect(snapshot.worstPct == 48)
        #expect(snapshot.quotas[0].resetsAt != nil)
    }

    @Test("plano legado: inclui limit_7d e booster wallet")
    func parseLegacyPlan() throws {
        let payload = """
        {
          "usages": {
            "limit_5h": {"used_ratio": 0.10, "reset_time": "2026-10-29T00:06:28Z"},
            "limit_7d": {"used_ratio": 0.25, "reset_time": "2026-11-04T00:00:00Z"},
            "limit_month_code": {"used_ratio": 0.5, "reset_time": "2026-11-29T00:00:00Z"}
          },
          "boosterWallet": {"balance": {"type": "BOOSTER", "amount": 2500000, "amountLeft": 1250000}}
        }
        """
        let snapshot = try KimiUsageProvider.parseUsages(Data(payload.utf8), fetchedAt: nil)
        #expect(snapshot.quotas.map(\.id) == ["5h", "weekly", "month-code", "extra"])
        #expect(snapshot.quotas.map(\.utilizationPct) == [10, 25, 50, 50])
    }

    @Test("payload invalido falha; usages vazio volta sem quotas mas ok")
    func parseEdgeCases() throws {
        #expect(throws: (any Error).self) {
            try KimiUsageProvider.parseUsages(Data("not json".utf8), fetchedAt: nil)
        }
        let empty = try KimiUsageProvider.parseUsages(Data("{}".utf8), fetchedAt: nil)
        #expect(empty.state == .ok)
        #expect(empty.quotas.isEmpty)
    }

    @Test("credencial exige access_token e converte expires_at epoch")
    func parseCredential() {
        let good = """
        {"access_token": "tok", "refresh_token": "ref", "expires_at": 1793219153,
         "scope": "kimi-code", "token_type": "Bearer", "expires_in": 3600}
        """
        let cred = KimiUsageProvider.parseCredential(Data(good.utf8))
        #expect(cred?.accessToken == "tok")
        #expect(cred?.refreshToken == "ref")
        #expect(cred?.expiresAt == Date(timeIntervalSince1970: 1793219153))

        #expect(KimiUsageProvider.parseCredential(Data("{}".utf8)) == nil)
        #expect(KimiUsageProvider.parseCredential(Data("not json".utf8)) == nil)
    }
}
