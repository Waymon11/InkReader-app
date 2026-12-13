import SwiftUI

struct SetupView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var input = Config.shared.baseURL
    var onSaved: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://你的NAS地址:8082", text: $input)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .textContentType(.URL)
                } header: {
                    Text("墨阅服务器地址")
                } footer: {
                    Text("填写墨阅服务器的地址（局域网 IP 或公网地址，含端口）。地址只存在本机，不会上传。")
                }
                Section {
                    Button("连接并进入书库") {
                        settings.saveBaseURL(input)
                        onSaved?()
                    }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("连接书库")
        }
    }
}
