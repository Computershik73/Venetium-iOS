// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// FOR LOOKING AT THE INTERFACE ONLY (--vi-fake-extensions), and to be taken out
// when the engine is there: three extensions that are none. Included at the end of
// vi_extensions_ui.mm.

namespace {

class FakeExtensions : public Extensions {
 public:
  FakeExtensions() {
    ExtensionFacts one;
    one.id = "ddkjiahejlhfcafbddmgiahcphecmpfh";
    one.name = "uBlock Origin Lite";
    one.version = "2026.12.20.1512";
    one.description =
        "An efficient content blocker. Blocks ads, trackers, miners, and more "
        "immediately upon installation.";
    one.permissions = {"Block content on any page",
                       "Read and change all your data on all websites"};
    one.options = GURL("https://example.com/options");
    one.store_page = GURL("https://chromewebstore.google.com/detail/x/" + one.id);
    all_.push_back(one);
    ExtensionFacts two = one;
    two.id = "eimadpbcbfnmbkopoojfekhnkhdbieeh";
    two.name = "Dark Reader";
    two.version = "4.9.103";
    two.description = "Dark mode for every website. Take care of your eyes.";
    two.permissions = {"Read and change all your data on all websites"};
    all_.push_back(two);
    ExtensionFacts three;
    three.id = "aapbdbdomjkkjkaonfhkkikfgjllcleb";
    three.name = "My own extension with quite a long name of several words";
    three.version = "0.1";
    three.source = ExtensionSource::kDirectory;
    three.enabled = false;
    three.problem = "It needs more permissions than before";
    all_.push_back(three);
  }

  void SetInterface(venetium::ExtensionsInterface* interface) override {
    interface_ = interface;
  }
  std::vector<ExtensionFacts> List() override { return all_; }
  void Icon(const std::string& id,
            int pixels,
            base::OnceCallback<void(const SkBitmap&)> done) override {
    SkBitmap bitmap;
    if (id[0] != 'a') {
      bitmap.allocN32Pixels(pixels, pixels);
      bitmap.eraseColor(id[0] == 'd' ? SkColorSetRGB(0x80, 0, 0)
                                     : SkColorSetRGB(0x20, 0x40, 0x60));
      bitmap.erase(SK_ColorWHITE,
                   SkIRect::MakeXYWH(pixels / 4, pixels / 4, pixels / 2,
                                     pixels / 2));
    }
    Later(0.3, base::BindOnce(std::move(done), bitmap));
  }
  void SetEnabled(const std::string& id, bool enabled) override {
    for (ExtensionFacts& one : all_) {
      if (one.id == id) {
        one.enabled = enabled;
        one.problem.clear();
      }
    }
    interface_->ExtensionsChanged();
  }
  void Uninstall(const std::string& id) override {
    std::erase_if(all_, [&](const auto& one) { return one.id == id; });
    interface_->ExtensionsChanged();
  }
  void Reload(const std::string& id) override { SetEnabled(id, true); }
  bool DeveloperMode() override { return developer_; }
  void SetDeveloperMode(bool on) override { developer_ = on; }
  void InstallFrom(const base::FilePath& path, Installed done) override {
    Ask("aapbdbdomjkkjkaonfhkkikfgjllcle" + std::string(1, 'c' + count_++),
        path.BaseName().value(), std::move(done));
  }
  void InstallFromStore(const std::string& id,
                        base::RepeatingCallback<void(double)> progress,
                        Installed done) override {
    for (int i = 1; i <= 10; ++i) {
      Later(0.2 * i, base::BindOnce(progress, i / 10.0));
    }
    Later(2, base::BindOnce(&FakeExtensions::Ask, base::Unretained(this), id,
                            "From the store", std::move(done)));
  }
  std::string IdOfStorePage(const GURL& url) override {
    const std::string path(url.path());
    const size_t at = path.rfind('/');
    return url.host() == "chromewebstore.google.com" &&
                   path.size() == at + 1 + 32
               ? path.substr(at + 1)
               : std::string();
  }
  bool IsInstalled(const std::string& id) override {
    return std::ranges::any_of(all_,
                               [&](const auto& one) { return one.id == id; });
  }
  void Update(base::OnceCallback<void(int)> done) override {
    Later(2, base::BindOnce(std::move(done), 1));
  }
  ExtensionButton Button(const std::string& id,
                         content::WebContents* tab) override {
    ExtensionButton button;
    button.there = button.popup = id[0] != 'a';
    button.enabled = id[0] == 'd' || tab;
    button.works_here = tab;
    if (id[0] == 'd') {
      button.badge = "128";
      button.badge_color = SkColorSetRGB(0x66, 0x66, 0x66);
    }
    return button;
  }
  std::unique_ptr<content::WebContents> Press(
      const std::string& id,
      content::WebContents* tab) override {
    std::unique_ptr<content::WebContents> contents =
        content::WebContents::Create(
            content::WebContents::CreateParams([Browser() browserContext]));
    // (The first of a fixed width, the second of any.)
    const std::string page =
        id[0] == 'd'
            ? "<!doctype html><meta charset=utf-8><style>body{width:320px;"
              "margin:0;padding:12px;box-sizing:border-box;font:15px "
              "sans-serif;background:%23eef}input{width:100%;font-size:16px}"
              "</style><h3>example.com</h3><p>Blocked here: <b>128</b><p>"
              "<button onclick=\"document.body.insertAdjacentHTML("
              "'beforeend','<p>one more line')\">More</button> <button "
              "onclick=\"window.close()\">Close</button><p><a target=_blank "
              "href=\"https://example.com/\">A link</a><p><input "
              "placeholder=\"A field at the end\">"
            : "<!doctype html><meta charset=utf-8><style>body{margin:0;"
              "background:%23181a1b;color:%23e8e6e3;font:16px sans-serif}"
              "div{padding:14px;border-bottom:1px solid %23444}</style>"
              "<div>On</div><div>Brightness</div><div>Contrast</div>"
              "<div>Sepia</div><div>Greyscale</div>";
    contents->GetController().LoadURLWithParams(
        content::NavigationController::LoadURLParams(
            GURL("data:text/html," + page)));
    return contents;
  }
  std::unique_ptr<content::WebContents> OpenPage(const std::string& id,
                                                 const GURL& url) override {
    return nullptr;
  }
  std::vector<ExtensionMenuItem> MenuFor(
      content::WebContents* tab,
      const ExtensionMenuPlace& place) override {
    std::vector<ExtensionMenuItem> items;
    for (int i = 0; i < 4; ++i) {
      ExtensionMenuItem item;
      item.extension_id = all_[i > 0].id;
      item.extension_name = all_[i > 0].name;
      item.title = i == 0 ? "Block this element" : "Item " + std::string(1, '0' + i);
      item.checkable = item.checked = i == 2;
      items.push_back(item);
    }
    return items;
  }
  void MenuItemChosen(content::WebContents* tab,
                      const ExtensionMenuPlace& place,
                      const ExtensionMenuItem& item) override {
    interface_->ShowExtensionNotice(item.extension_id, "1", item.extension_name,
                                    "Chosen: " + item.title);
  }
  void NoticeTapped(const std::string& id, const std::string& notice) override {
    Say(@"The notice was touched");
  }
  void NoticeClosed(const std::string& id, const std::string& notice) override {
  }
  void TabOpened(content::WebContents* tab) override { Tell("opened", tab); }
  void TabSelected(content::WebContents* tab) override {
    Tell("selected", tab);
  }
  void TabMoved(content::WebContents* tab, int from, int to) override {}
  void TabClosing(content::WebContents* tab) override { Tell("closing", tab); }
  uint64_t Memory(const std::string& id) override {
    return id[0] == 'd' ? 9437184 : 3250000;
  }

 private:
  static void Later(double seconds, base::OnceClosure what) {
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE, std::move(what), base::Seconds(seconds));
  }
  void Tell(const char* what, content::WebContents* tab) {
    LOG(WARNING) << "vi: a tab is " << what << ", " << interface_->Tabs().size()
                 << " have a page";
  }
  void Ask(const std::string& id, const std::string& name, Installed done) {
    ExtensionQuestion question;
    question.id = id;
    question.name = name;
    question.version = "1.2.3";
    question.permissions = {
        "Read and change all your data on all websites",
        "Display notifications", "Modify data you copy and paste",
        "Manage your downloads"};
    interface_->AskAboutExtension(
        question, base::BindOnce(&FakeExtensions::Answered,
                                 base::Unretained(this), question,
                                 std::move(done)));
  }
  void Answered(const ExtensionQuestion& question, Installed done, bool yes) {
    if (!yes) {
      std::move(done).Run("", "");
      return;
    }
    ExtensionFacts facts;
    facts.id = question.id;
    facts.name = question.name;
    facts.version = question.version;
    facts.permissions = question.permissions;
    all_.push_back(facts);
    interface_->ExtensionsChanged();
    std::move(done).Run(question.id, "");
  }

  raw_ptr<venetium::ExtensionsInterface> interface_ = nullptr;
  std::vector<ExtensionFacts> all_;
  bool developer_ = false;
  int count_ = 0;
};

Extensions* Fake() {
  static base::NoDestructor<FakeExtensions> fake;
  return fake.get();
}

}  // namespace
