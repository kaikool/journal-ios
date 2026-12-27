import SwiftUI

struct ForecastDashboard: View {
    @ObservedObject var model: PreTradeAnalysisViewModel
    let account: String
    let vi: Bool

    var body: some View {
        AppCard {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 12) {
                    history
                    Stepper(value: $model.costBps, in: 0...500) {
                        Text(vi ? "Chi phí hai chiều · \(model.costBps) bp" : "Round trip · \(model.costBps) bp")
                    }
                    .disabled(model.isAnalyzing)
                    .onChange(of: model.costBps) { _, _ in model.refreshStatistics(account: account) }
                    Text(vi
                         ? "1 bp = 0,01% giá vào. Nhập tổng spread, phí và trượt giá ước tính. 0 bp chưa trừ phí. Chỉ hiện mẫu cùng mức phí."
                         : "1 bp = 0.01% of entry. Include estimated spread, fees and slippage. Zero excludes costs. Only matching cost samples appear.")
                    if model.statistics.isEmpty {
                        Text(vi ? "Chưa có dự báo cho bộ lọc này." : "No forecasts for this selection.")
                    }
                    ForEach(model.statistics) { row in
                        Divider()
                        results(row)
                    }
                    Text(vi
                         ? "Mô phỏng khi giá chạm Entry trong 4 nến M15 trọn vẹn tiếp theo. Thoát ở SL, TP1 hoặc cuối giờ. Không xét điều kiện kích hoạt bằng lời. Mỗi mô hình lấy mẫu đầu tiên trong các khoảng không chồng lấn. Cập nhật khi tải nến."
                         : "Simulated entry on touch during the next four full M15 bars. Exit at SL, TP1 or horizon close. Verbal triggers excluded. First non-overlapping sample per model. Updates on candle refresh.")
                    Text(vi
                         ? "Trọng số gợi ý từ 0,75 đến 1,25 sau 30 mẫu đã khớp và rõ kết quả. R là khoảng cách Entry–SL. MFE/MAE là mức tối thiểu quan sát được."
                         : "Advisory weights range from 0.75 to 1.25 after 30 resolved fills. R is entry-to-stop distance. MFE/MAE are observed lower bounds.")
                }
                .font(AppTypography.caption)
                .foregroundStyle(AppColors.secondaryText)
                .padding(.top, 10)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(vi ? "Hiệu suất dự báo AI" : "AI forecast performance")
                        .font(AppTypography.cardHeader)
                    Text("\(model.selectedSymbol) · M15 · \(model.activeProvider)")
                        .font(AppTypography.caption)
                        .foregroundStyle(AppColors.secondaryText)
                }
            }
        }
    }

    private var history: some View {
        let a = model.analogues
        return VStack(alignment: .leading, spacing: 6) {
            Text(vi ? "\(a.total) mẫu tương tự · 8 nến đã đóng" : "\(a.total) analogues · 8 closed bars")
                .font(AppTypography.captionBold)
            if a.total > 0 {
                HStack {
                    Text("↑ \(a.up)").foregroundStyle(AppColors.profit)
                    Text("↓ \(a.down)").foregroundStyle(AppColors.loss)
                    Text("= \(a.unchanged)")
                }
            }
            Text(vi
                 ? "Cùng hướng giá, vị trí trong biên và hướng nến cuối. Đếm biến động giờ sau, không phải xác suất thắng."
                 : "Same trend, range zone and last candle direction. Next-hour movement counts, not win probabilities.")
        }
    }

    private func results(_ row: ForecastLab.Stats) -> some View {
        let resolved = row.returns.count
        let mean = row.mean.map { String(format: "%+.2fR", NSDecimalNumber(decimal: $0).doubleValue) } ?? "—"
        let weight = String(format: "%.2f×", row.weight)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(row.model == "Final" ? (vi ? "Kết luận cuối" : "Final answer") : row.model)
                Spacer()
                Text(mean)
            }
            .font(AppTypography.metricCompact)
            .foregroundStyle(AppColors.primaryText)
            Text(vi ? "R trung bình · \(resolved) mẫu đã khớp" : "Mean R · \(resolved) resolved fills")
            if row.model != "Final" {
                Text(vi ? "Trọng số \(weight)" : "Weight \(weight)")
            }
            Text("TP1 \(row.count(.target)) · SL \(row.count(.stop)) · \(vi ? "Hết giờ" : "Timed out") \(row.count(.timeout))")
            Text(vi
                 ? "Đứng ngoài \(row.count(.flat)) · Chưa khớp \(row.count(.unfilled)) · Không rõ \(row.count(.ambiguous))"
                 : "Flat \(row.count(.flat)) · Unfilled \(row.count(.unfilled)) · Ambiguous \(row.count(.ambiguous))")
            Text(vi
                 ? "Đang chờ \(row.count(.pending)) · Thiếu nến \(row.count(.missing)) · Sai định dạng \(row.count(.invalid))"
                 : "Pending \(row.count(.pending)) · Missing bars \(row.count(.missing)) · Invalid \(row.count(.invalid))")
            if let last = row.sample.last(where: { $0.netR != nil }) {
                Text(vi ? "Lần khớp gần nhất" : "Latest resolved fill")
                Text(last.issued, style: .date) + Text(" · ") + Text(last.issued, style: .time)
                Text(String(format: "MFE %.2fR · MAE %.2fR", NSDecimalNumber(decimal: last.favorableR).doubleValue,
                            NSDecimalNumber(decimal: last.adverseR).doubleValue))
            }
        }
    }
}
