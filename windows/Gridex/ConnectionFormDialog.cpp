#include "pch.h"
#include "xaml-includes.h"
#include <winrt/Windows.UI.h>
#include <winrt/Microsoft.Windows.Storage.Pickers.h>
#include "ConnectionFormDialog.h"
#include "Models/AppSettings.h"
#include "App.xaml.h"
#if __has_include("ConnectionFormDialog.g.cpp")
#include "ConnectionFormDialog.g.cpp"
#endif

namespace winrt::Gridex::implementation
{
    namespace mux = winrt::Microsoft::UI::Xaml;
    namespace muxc = winrt::Microsoft::UI::Xaml::Controls;

    ConnectionFormDialog::ConnectionFormDialog()
    {
        InitializeComponent();
        PopulateGroupCombo();
    }

    void ConnectionFormDialog::PopulateGroupCombo()
    {
        auto combo = GroupCombo();
        combo.Items().Clear();
        // First item: no group
        combo.Items().Append(winrt::box_value(winrt::hstring(L"(None)")));
        // Load groups from settings
        auto s = DBModels::AppSettings::Load();
        for (const auto& g : s.connectionGroups)
            combo.Items().Append(winrt::box_value(winrt::hstring(g)));
        combo.SelectedIndex(0);
    }

    void ConnectionFormDialog::SetDatabaseType(DBModels::DatabaseType type)
    {
        dbType_ = type;
        PortInput().Value(static_cast<double>(DBModels::DatabaseTypeDefaultPort(type)));
        UpdateFieldVisibility();
        BuildColorTagPicker();
    }

    void ConnectionFormDialog::UpdateFieldVisibility()
    {
        bool isSqlite = (dbType_ == DBModels::DatabaseType::SQLite);
        bool isRedis = (dbType_ == DBModels::DatabaseType::Redis);
        bool isMongo = (dbType_ == DBModels::DatabaseType::MongoDB);
        bool isHana = (dbType_ == DBModels::DatabaseType::HANA);

        // Guard: HanaInputModeCombo may not exist yet during initialization
        auto hanaCombo = HanaInputModeCombo();
        auto hanaLabel = HanaInputModeLabel();
        auto hanaHdiSection = HanaHdiSection();
        bool isHanaJsonMode = isHana && hanaCombo && hanaCombo.SelectedIndex() == 1;

        auto show = mux::Visibility::Visible;
        auto hide = mux::Visibility::Collapsed;

        // HANA Input Mode selector shown only for HANA
        if (hanaLabel) hanaLabel.Visibility(isHana ? show : hide);
        if (hanaCombo) hanaCombo.Visibility(isHana ? show : hide);

        // MongoDB URI + Options section (shown only for MongoDB)
        if (auto uriLabel = UriLabel()) uriLabel.Visibility(isMongo ? show : hide);
        if (auto mongoSection = MongoUriSection()) mongoSection.Visibility(isMongo ? show : hide);

        // Network fields hidden for SQLite, Redis, and HANA in JSON mode
        bool hideNetworkFields = isSqlite || isHanaJsonMode;
        if (auto hostLabel = HostLabel()) hostLabel.Visibility(hideNetworkFields ? hide : show);
        if (auto hostRow = HostRow()) hostRow.Visibility(hideNetworkFields ? hide : show);

        // User row hidden for SQLite, Redis, and HANA in JSON mode
        if (auto userLabel = UserLabel()) userLabel.Visibility((isSqlite || isRedis || isHanaJsonMode) ? hide : show);
        if (auto userRow = UserRow()) userRow.Visibility((isSqlite || isRedis || isHanaJsonMode) ? hide : show);

        // Password row hidden for SQLite and HANA in JSON mode
        if (auto pwdLabel = PasswordLabel()) pwdLabel.Visibility((isSqlite || isHanaJsonMode) ? hide : show);
        if (auto pwdRow = PasswordRow()) pwdRow.Visibility((isSqlite || isHanaJsonMode) ? hide : show);

        // SSL keys hidden for SQLite, Redis, MongoDB, and HANA (HANA SSL via connection)
        if (auto sslKeysLabel = SslKeysLabel()) sslKeysLabel.Visibility((isSqlite || isRedis || isMongo || isHana) ? hide : show);
        if (auto sslKeysRow = SslKeysRow()) sslKeysRow.Visibility((isSqlite || isRedis || isMongo || isHana) ? hide : show);

        // SSH toggle hidden for SQLite AND Redis
        if (auto sshToggle = SshToggle()) sshToggle.Visibility((isSqlite || isRedis) ? hide : show);

        // Show SQLite file section only for SQLite
        if (auto fileLabel = FileLabel()) fileLabel.Visibility(isSqlite ? show : hide);
        if (auto sqliteSection = SqliteFileSection()) sqliteSection.Visibility(isSqlite ? show : hide);

        // HANA HDI section shown only for HANA in JSON mode
        if (hanaHdiSection) hanaHdiSection.Visibility(isHanaJsonMode ? show : hide);

        // Adjust Database field placeholder per type
        if (auto dbInput = DatabaseInput())
        {
            if (isRedis)
                dbInput.PlaceholderText(L"0");
            else if (isMongo)
                dbInput.PlaceholderText(L"mydb (or leave empty for URI)");
            else if (dbType_ == DBModels::DatabaseType::MSSQLServer)
                dbInput.PlaceholderText(L"master");
            else if (isHana)
                dbInput.PlaceholderText(L"HDI container name");
            else if (!isSqlite)
                dbInput.PlaceholderText(L"mydb");
        }
    }

    void ConnectionFormDialog::BuildColorTagPicker()
    {
        auto panel = ColorTagPicker();
        panel.Children().Clear();

        for (const auto& info : DBModels::GetColorTags())
        {
            auto swatch = muxc::Button();
            swatch.Width(28);
            swatch.Height(20);
            swatch.CornerRadius(mux::CornerRadiusHelper::FromUniformRadius(4));
            swatch.Padding(mux::ThicknessHelper::FromUniformLength(0));
            auto color = winrt::Windows::UI::ColorHelper::FromArgb(255, info.r, info.g, info.b);
            swatch.Background(mux::Media::SolidColorBrush(color));

            auto tag = info.tag;
            swatch.Click([this, tag](auto const&, auto const&) { selectedColor_ = tag; });
            panel.Children().Append(swatch);
        }
    }

    std::wstring ConnectionFormDialog::GetPassword()
    {
        if (auto pwd = PasswordInput())
            return std::wstring(pwd.Password());
        return L"";
    }

    DBModels::ConnectionConfig ConnectionFormDialog::GetConnectionConfig()
    {
        DBModels::ConnectionConfig config;
        config.name = std::wstring(NameInput().Text());
        config.databaseType = dbType_;

        // Read selected group (index 0 = "(None)" = no group)
        int groupIdx = GroupCombo().SelectedIndex();
        if (groupIdx > 0)
        {
            auto item = GroupCombo().Items().GetAt(groupIdx);
            config.group = std::wstring(winrt::unbox_value<winrt::hstring>(item));
        }

        // For HANA: use parsed HDI info if available, otherwise fall back to manual fields
        if (dbType_ == DBModels::DatabaseType::HANA && parsedHdiInfo_.has_value())
        {
            const auto& info = *parsedHdiInfo_;
            config.host = info.host;
            config.port = info.port;
            config.username = info.user;
            config.database = std::wstring(HdiDatabaseInput().Text());
            if (config.database.empty())
                config.database = info.database;
        }
        else if (dbType_ == DBModels::DatabaseType::HANA && HanaInputModeCombo() && HanaInputModeCombo().SelectedIndex() == 1)
        {
            // Use HDI section fields directly (even without parsedHdiInfo_, user may have edited)
            config.host = std::wstring(HdiHostInput().Text());
            config.port = static_cast<uint16_t>(HdiPortInput().Value());
            config.username = std::wstring(HdiUserInput().Text());
            config.database = std::wstring(HdiDatabaseInput().Text());
        }
        else
        {
            config.host = std::wstring(HostInput().Text());
            config.port = static_cast<uint16_t>(PortInput().Value());
            config.username = std::wstring(UserInput().Text());
            config.database = std::wstring(DatabaseInput().Text());
        }

        config.colorTag = selectedColor_;
        auto sslIdx = SslModeInput().SelectedIndex();
        config.sslMode = static_cast<DBModels::SSLMode>(sslIdx);
        config.sslEnabled = (sslIdx != 1);
        if (dbType_ == DBModels::DatabaseType::SQLite)
            config.filePath = std::wstring(FilePathInput().Text());
        if (dbType_ == DBModels::DatabaseType::MongoDB)
        {
            config.connectionUri = std::wstring(UriInput().Text());
            config.mongoOptions = std::wstring(MongoOptionsInput().Text());
        }
        if (SshToggle().IsChecked().Value())
        {
            DBModels::SSHTunnelConfig ssh;
            ssh.host = std::wstring(SshHostInput().Text());
            ssh.port = static_cast<uint16_t>(SshPortInput().Value());
            ssh.username = std::wstring(SshUserInput().Text());
            ssh.password = std::wstring(SshPasswordInput().Password());
            ssh.authMethod = static_cast<DBModels::SSHAuthMethod>(SshAuthInput().SelectedIndex());
            ssh.keyPath = std::wstring(SshKeyInput().Text());
            config.sshConfig = ssh;
        }
        return config;
    }

    void ConnectionFormDialog::SetConnectionConfig(const DBModels::ConnectionConfig& config)
    {
        // Set database type FIRST so it doesn't overwrite user fields with defaults
        SetDatabaseType(config.databaseType);

        NameInput().Text(winrt::hstring(config.name));

        // Select group in combo (or add if not in settings yet)
        if (!config.group.empty())
        {
            auto combo = GroupCombo();
            int foundIdx = -1;
            for (uint32_t i = 0; i < combo.Items().Size(); i++)
            {
                auto item = winrt::unbox_value<winrt::hstring>(combo.Items().GetAt(i));
                if (std::wstring(item) == config.group) { foundIdx = static_cast<int>(i); break; }
            }
            if (foundIdx < 0)
            {
                combo.Items().Append(winrt::box_value(winrt::hstring(config.group)));
                foundIdx = static_cast<int>(combo.Items().Size()) - 1;
            }
            combo.SelectedIndex(foundIdx);
        }

        HostInput().Text(winrt::hstring(config.host));
        PortInput().Value(static_cast<double>(config.port));
        UserInput().Text(winrt::hstring(config.username));
        PasswordInput().Password(winrt::hstring(config.password));
        DatabaseInput().Text(winrt::hstring(config.database));

        // For HANA connections, also populate HDI container field
        if (config.databaseType == DBModels::DatabaseType::HANA)
        {
            HdiDatabaseInput().Text(winrt::hstring(config.database));
            // Store connection info for potential re-export
            ::Gridex::HanaConnectionInfo info;
            info.host = config.host;
            info.port = config.port;
            info.user = config.username;
            info.database = config.database;
            parsedHdiInfo_ = info;
        }
        SslModeInput().SelectedIndex(static_cast<int>(config.sslMode));
        FilePathInput().Text(winrt::hstring(config.filePath));
        UriInput().Text(winrt::hstring(config.connectionUri));
        MongoOptionsInput().Text(winrt::hstring(config.mongoOptions));
        selectedColor_ = config.colorTag;
        if (config.sshConfig.has_value())
        {
            SshToggle().IsChecked(true);
            SshSection().Visibility(mux::Visibility::Visible);
            SshHostInput().Text(winrt::hstring(config.sshConfig->host));
            SshPortInput().Value(static_cast<double>(config.sshConfig->port));
            SshUserInput().Text(winrt::hstring(config.sshConfig->username));
            SshPasswordInput().Password(winrt::hstring(config.sshConfig->password));
            SshAuthInput().SelectedIndex(static_cast<int>(config.sshConfig->authMethod));
            SshKeyInput().Text(winrt::hstring(config.sshConfig->keyPath));
        }
    }

    void ConnectionFormDialog::SshToggle_Click(
        winrt::Windows::Foundation::IInspectable const&, mux::RoutedEventArgs const&)
    {
        bool show = SshToggle().IsChecked().Value();
        SshSection().Visibility(show ? mux::Visibility::Visible : mux::Visibility::Collapsed);
    }

    void ConnectionFormDialog::SshAuth_Changed(
        winrt::Windows::Foundation::IInspectable const&, muxc::SelectionChangedEventArgs const&)
    {
        // Guard: event can fire during InitializeComponent before elements exist
        auto pwd = SshPasswordInput();
        auto key = SshKeySection();
        if (!pwd || !key) return;

        auto idx = SshAuthInput().SelectedIndex();
        pwd.Visibility((idx == 0 || idx == 2) ? mux::Visibility::Visible : mux::Visibility::Collapsed);
        key.Visibility((idx == 1 || idx == 2) ? mux::Visibility::Visible : mux::Visibility::Collapsed);
    }

    winrt::fire_and_forget ConnectionFormDialog::BrowseFile_Click(
        winrt::Windows::Foundation::IInspectable const&, mux::RoutedEventArgs const&)
    {
        auto lifetime = get_strong();
        try
        {
            winrt::Microsoft::UI::WindowId windowId{
                reinterpret_cast<uint64_t>(
                    winrt::Gridex::implementation::App::MainHwnd) };
            winrt::Microsoft::Windows::Storage::Pickers::FileOpenPicker picker(windowId);
            picker.FileTypeFilter().Append(L".db");
            picker.FileTypeFilter().Append(L".sqlite");
            picker.FileTypeFilter().Append(L".sqlite3");
            picker.FileTypeFilter().Append(L".db3");

            auto pickedFile = co_await picker.PickSingleFileAsync();
            if (!pickedFile) co_return;
            FilePathInput().Text(pickedFile.Path());
        }
        catch (...) {}
    }

    winrt::fire_and_forget ConnectionFormDialog::BrowseSshKey_Click(
        winrt::Windows::Foundation::IInspectable const&, mux::RoutedEventArgs const&)
    {
        auto lifetime = get_strong();
        try
        {
            winrt::Microsoft::UI::WindowId windowId{
                reinterpret_cast<uint64_t>(
                    winrt::Gridex::implementation::App::MainHwnd) };
            winrt::Microsoft::Windows::Storage::Pickers::FileOpenPicker picker(windowId);
            picker.FileTypeFilter().Append(L".pem");
            picker.FileTypeFilter().Append(L".ppk");
            picker.FileTypeFilter().Append(L".key");

            auto pickedFile = co_await picker.PickSingleFileAsync();
            if (!pickedFile) co_return;
            SshKeyInput().Text(pickedFile.Path());
        }
        catch (...) {}
    }

    void ConnectionFormDialog::SaveButton_Click(
        winrt::Windows::Foundation::IInspectable const&, mux::RoutedEventArgs const&)
    {
        if (OnSave) OnSave();
    }
    void ConnectionFormDialog::TestButton_Click(
        winrt::Windows::Foundation::IInspectable const&, mux::RoutedEventArgs const&)
    {
        if (OnTest) OnTest();
    }
    void ConnectionFormDialog::ConnectButton_Click(
        winrt::Windows::Foundation::IInspectable const&, mux::RoutedEventArgs const&)
    {
        if (OnConnect) OnConnect();
    }

    winrt::fire_and_forget ConnectionFormDialog::HdiImportFile_Click(
        winrt::Windows::Foundation::IInspectable const&, mux::RoutedEventArgs const&)
    {
        auto lifetime = get_strong();
        try
        {
            winrt::Microsoft::UI::WindowId windowId{
                reinterpret_cast<uint64_t>(
                    winrt::Gridex::implementation::App::MainHwnd) };
            winrt::Microsoft::Windows::Storage::Pickers::FileOpenPicker picker(windowId);
            picker.FileTypeFilter().Append(L".json");
            picker.FileTypeFilter().Append(L"*");

            auto pickedFile = co_await picker.PickSingleFileAsync();
            if (!pickedFile) co_return;
            // Set file path to JSON input - user can paste content or load from file
            HdiJsonInput().Text(pickedFile.Path());
            HdiValidate_Click(nullptr, nullptr);
        }
        catch (...) {}
    }

    void ConnectionFormDialog::HdiValidate_Click(
        winrt::Windows::Foundation::IInspectable const&, mux::RoutedEventArgs const&)
    {
        parsedHdiInfo_.reset();
        HdiErrorText().Visibility(mux::Visibility::Collapsed);
        HdiPreviewBorder().Visibility(mux::Visibility::Collapsed);
        HdiHostInput().Text(winrt::hstring(L""));
        HdiPortInput().Value(30013);
        HdiUserInput().Text(winrt::hstring(L""));
        HdiDatabaseInput().Text(winrt::hstring(L""));

        winrt::hstring jsonText = HdiJsonInput().Text();
        std::wstring json(jsonText.c_str());
        if (json.empty()) return;

        try
        {
            // Try VCAP_SERVICES format first, then Gridex format
            ::Gridex::HanaConnectionInfo info = ::Gridex::VCAPParser::parseVCAPServices(json);
            if (info.host.empty())
            {
                info = ::Gridex::VCAPParser::parseGridexFormat(json);
            }

            if (info.host.empty())
            {
                HdiErrorText().Text(winrt::hstring(L"No HANA connection info found in JSON"));
                HdiErrorText().Visibility(mux::Visibility::Visible);
                return;
            }

            parsedHdiInfo_ = info;

            // Auto-fill the connection fields (read-only until "Change" is clicked)
            HdiHostInput().Text(winrt::hstring(info.host));
            HdiPortInput().Value(static_cast<double>(info.port));
            HdiUserInput().Text(winrt::hstring(info.user));
            HdiDatabaseInput().Text(winrt::hstring(info.database.empty() ? L"" : info.database));

            // Update preview
            HdiPreviewHost().Text(winrt::hstring(L"host: " + info.host));
            HdiPreviewPort().Text(winrt::hstring(L"port: " + std::to_wstring(info.port)));
            HdiPreviewUser().Text(winrt::hstring(L"user: " + info.user));
            HdiPreviewContainer().Text(winrt::hstring(L"container: " + info.database));
            HdiPreviewBorder().Visibility(mux::Visibility::Visible);
        }
        catch (...)
        {
            HdiErrorText().Text(winrt::hstring(L"Failed to parse JSON"));
            HdiErrorText().Visibility(mux::Visibility::Visible);
        }
    }

    void ConnectionFormDialog::HdiChangeFields_Click(
        winrt::Windows::Foundation::IInspectable const&, mux::RoutedEventArgs const&)
    {
        // Enable editing of the auto-filled fields
        HdiHostInput().IsReadOnly(false);
        HdiPortInput().IsEnabled(true);
        HdiUserInput().IsReadOnly(false);
        HdiDatabaseInput().IsReadOnly(false);
        HdiHostInput().Background(mux::Media::SolidColorBrush(winrt::Windows::UI::Colors::White()));
        HdiUserInput().Background(mux::Media::SolidColorBrush(winrt::Windows::UI::Colors::White()));
        HdiDatabaseInput().Background(mux::Media::SolidColorBrush(winrt::Windows::UI::Colors::White()));
    }

    void ConnectionFormDialog::HdiClear_Click(
        winrt::Windows::Foundation::IInspectable const&, mux::RoutedEventArgs const&)
    {
        parsedHdiInfo_.reset();
        HdiJsonInput().Text(winrt::hstring(L""));
        HdiHostInput().Text(winrt::hstring(L""));
        HdiPortInput().Value(30013);
        HdiUserInput().Text(winrt::hstring(L""));
        HdiDatabaseInput().Text(winrt::hstring(L""));
        HdiErrorText().Visibility(mux::Visibility::Collapsed);
        HdiPreviewBorder().Visibility(mux::Visibility::Collapsed);
        // Reset to read-only state
        HdiHostInput().IsReadOnly(true);
        HdiPortInput().IsEnabled(false);
        HdiUserInput().IsReadOnly(true);
        HdiDatabaseInput().IsReadOnly(true);
        HdiHostInput().Background(mux::Media::SolidColorBrush(winrt::Windows::UI::Colors::LightGray()));
        HdiUserInput().Background(mux::Media::SolidColorBrush(winrt::Windows::UI::Colors::LightGray()));
        HdiDatabaseInput().Background(mux::Media::SolidColorBrush(winrt::Windows::UI::Colors::LightGray()));
    }

    void ConnectionFormDialog::HanaInputMode_Changed(
        winrt::Windows::Foundation::IInspectable const&,
        muxc::SelectionChangedEventArgs const&)
    {
        // Guard: event can fire during InitializeComponent before elements exist
        auto combo = HanaInputModeCombo();
        if (!combo) return;

        UpdateFieldVisibility();
    }
}
