import SwiftUI

struct HomeView: View {
    @StateObject private var viewModel = HomeViewModel()
    @Binding var isLoggedIn: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Text("欢迎：\(viewModel.userName)")
                    .font(.title2)
                    .fontWeight(.semibold)
                    .padding(.top, 40)

                VStack(spacing: 20) {
                    NavigationLink {
                        InventoryListView()
                    } label: {
                        HomeButton(title: "库存盘点", systemImage: "doc.text.magnifyingglass", color: .blue)
                    }

                    NavigationLink {
                        SyncView()
                    } label: {
                        HomeButton(title: "条码同步", systemImage: "arrow.triangle.2.circlepath", color: .green)
                    }

                    Button {
                        viewModel.logout()
                        isLoggedIn = false
                    } label: {
                        HomeButton(title: "注销", systemImage: "rectangle.portrait.and.arrow.right", color: .red)
                    }
                }

                Spacer()
            }
            .navigationTitle("主页")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct HomeButton: View {
    let title: String
    let systemImage: String
    let color: Color

    var body: some View {
        HStack {
            Image(systemName: systemImage).font(.system(size: 32))
            Text(title).font(.title3)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(height: 80)
        .background(color)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
