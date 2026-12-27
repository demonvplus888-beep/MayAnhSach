import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var cam: CameraModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Chống cháy đèn", isOn: $cam.guardLight)
                    Toggle("Lưới và thước cân ngang", isOn: $cam.grid)
                    Toggle("3× bằng cam tele", isOn: $cam.useTele)
                } footer: {
                    Text("Bình thường nút 3× dùng cam chính nên không có vết. Cam tele nét hơn nhưng có thể còn lộ vết hỏng.")
                }
                Section("File chưa lưu vào Ảnh") {
                    if cam.pending == 0 {
                        Text("Không có file nào. Mọi ảnh và video đã được lưu.")
                    } else {
                        Text("Còn \(cam.pending) file, đang giữ an toàn trong app Tệp, thư mục Chua luu.")
                        Button("Lưu lại ngay") { cam.retrySaving() }
                    }
                }
                Section {
                    NavigationLink("Kiểm tra máy") { DiagnosticsView() }
                }
            }
            .navigationTitle("Cài đặt")
        }
    }
}
