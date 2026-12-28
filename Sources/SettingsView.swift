import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var cam: CameraModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Chống cháy đèn", isOn: $cam.guardLight)
                    Toggle("Xoá bóng đèn trong ảnh", isOn: $cam.fixGhost)
                    Toggle("Lưới và thước cân ngang", isOn: $cam.grid)
                    Toggle("3× bằng cam tele", isOn: $cam.useTele)
                } footer: {
                    Text("Bóng đèn là đốm xanh do kính ống phản xạ, thường nằm đối diện với đèn. App chỉ xoá khi chắc chắn, và chỉ trong ảnh.\n\nBình thường nút 3× dùng cam chính nên không có vết. Cam tele nét hơn nhưng có thể còn lộ vết hỏng.")
                }
                Section {
                    LabeledContent("Zoom 0,5× tới 9× liền mạch", value: cam.seamless)
                    ForEach(cam.journal, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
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
