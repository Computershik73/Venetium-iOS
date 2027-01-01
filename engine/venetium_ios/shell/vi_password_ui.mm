// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#import "venetium_ios/shell/vi_password_ui.h"

#import <LocalAuthentication/LocalAuthentication.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>

#include <algorithm>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "content/public/browser/web_contents.h"
#include "content/shell/browser/shell.h"
#include "net/base/auth.h"
#include "url/gurl.h"
#import "venetium_ios/shell/vi_browser.h"
#import "venetium_ios/shell/vi_browser_parts.h"
#import "venetium_ios/shell/vi_files.h"
#import "venetium_ios/shell/vi_icons.h"
#import "venetium_ios/shell/vi_info_bar.h"
#import "venetium_ios/shell/vi_look.h"
#include "venetium_ios/shell/vi_password_store.h"
#include "venetium_ios/shell/vi_passwords.h"
#import "venetium_ios/shell/vi_site_icons.h"
#import "venetium_ios/shell/vi_store.h"
#import "venetium_ios/shell/vi_strings.h"

// (UIAlertView is on every iOS from 5 to 10; what took its place is iOS 8's.)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

// (RenderWidgetUIView's, content's view of a page: render_widget_host_view_ios_-
// uiview.h.)
@interface NSObject (VIPageView)
- (void)setEmbedderAccessoryItems:(NSArray*)items;
@end

using venetium::Login;
using venetium::PasswordPage;
using venetium::Passwords;
using venetium::PasswordStore;

namespace {

// How long (s) the owner's word holds for looking at passwords, and how long one
// that was copied stays in the pasteboard.
constexpr NSTimeInterval kOwnerFor = 60;
constexpr int64_t kCopiedFor = 90;
// From so many on the list can be searched.
constexpr size_t kSearchedFrom = 8;

NSString* Text(const std::u16string& text) {
  return base::SysUTF16ToNSString(text);
}

NSString* Trimmed(NSString* text) {
  return [text ?: @""
      stringByTrimmingCharactersInSet:[NSCharacterSet
                                          whitespaceAndNewlineCharacterSet]];
}

// "example.com", or with its port, or "http://" where that matters.
NSString* SiteText(const GURL& site) {
  std::string host(site.host());
  if (base::StartsWith(host, "www.")) {
    host = host.substr(4);
  }
  if (site.has_port()) {
    host += ":" + std::string(site.port());
  }
  return base::SysUTF8ToNSString(host);
}

NSString* NameText(const Login& login) {
  return login.username.empty() ? L(@"No user name") : Text(login.username);
}

void Say(NSString* text) {
  [[VIBrowserController sharedController] showNotice:text];
}

// The device's owner asked for a finger or the passcode, where iOS can (from 8
// on) and there is one. (Before that a device's lock is all there is.)
void AskForOwner(void (^then)(void)) {
  static NSTimeInterval until = 0;
  const NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
  dlopen("/System/Library/Frameworks/LocalAuthentication.framework/"
         "LocalAuthentication",
         RTLD_LAZY);
  Class contextClass = NSClassFromString(@"LAContext");
  if (!contextClass || now < until) {
    then();
    return;
  }
  LAContext* context = [[contextClass alloc] init];
  // (With the passcode in a finger's place from iOS 9 on; on iOS 8 the finger
  // alone.)
  LAPolicy policy = static_cast<LAPolicy>(2);
  if (kCFCoreFoundationVersionNumber < 1240.1 /* iOS 9.0 */) {
    policy = static_cast<LAPolicy>(1);
  }
  NSError* error = nil;
  if (![context canEvaluatePolicy:policy error:&error]) {
    then();
    return;
  }
  [context evaluatePolicy:policy
          localizedReason:L(@"To show saved passwords")
                    reply:^(BOOL allowed, NSError*) {
                      dispatch_async(dispatch_get_main_queue(), ^{
                        if (allowed) {
                          until = [NSDate timeIntervalSinceReferenceDate] +
                                  kOwnerFor;
                          then();
                        }
                      });
                    }];
}

void CopyPassword(NSString* password) {
  UIPasteboard* board = [UIPasteboard generalPasteboard];
  board.string = password;
  const NSInteger mine = board.changeCount;
  Say(L(@"Password copied"));
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kCopiedFor * NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   if (board.changeCount == mine) {
                     board.string = @"";
                   }
                 });
}

}  // namespace

// --- What the deciding part asks for ----------------------------------------

@interface VIKeyButton : NSObject
+ (VIKeyButton*)shared;
- (void)showOver:(content::WebContents*)contents
            page:(const PasswordPage&)page
          logins:(const std::vector<Login>&)logins
        makesOne:(BOOL)makesOne;
@end

namespace {

class Client : public venetium::PasswordClient {
 public:
  bool Fills() override { return [VIStore sharedStore].fillsInPasswords; }

  bool Offers(const GURL& site) override {
    VIStore* store = [VIStore sharedStore];
    return store.offersToSavePasswords &&
           ![[store sitesWithoutPasswords] containsObject:SiteText(site)];
  }

  const std::vector<Login>& Logins() override {
    return PasswordStore::Get().Logins();
  }

  std::u16string PasswordOf(const Login& login) override {
    return PasswordStore::Get().PasswordOf(login);
  }

  bool Keep(const Login& login, const std::u16string& password) override {
    return PasswordStore::Get().Keep(login, password);
  }

  void WasUsed(const Login& login) override {
    PasswordStore::Get().WasUsed(login);
  }

  void Ask(content::WebContents* contents,
           const Login& login,
           const std::u16string& password,
           bool update) override {
    static VIInfoBar* last = nil;
    if (last) {
      [[VIBrowserController sharedController] hideInfoBar:last];
    }
    VIInfoBar* bar = [[VIInfoBar alloc] initWithIcon:VIIconKey];
    last = bar;
    bar.wraps = YES;
    NSString* site = SiteText(login.site);
    bar.text = [NSString
        stringWithFormat:update ? L(@"Update the password for %@?")
                                : L(@"Save the password for %@?"),
                         site];
    bar.detail = NameText(login);
    bar.buttons = update ? @[ L(@"Update") ] : @[ L(@"Save"), L(@"Never") ];
    const Login kept = login;
    const std::u16string word = password;
    __weak VIInfoBar* weakBar = bar;
    bar.tapped = ^(NSUInteger index) {
      [[VIBrowserController sharedController] hideInfoBar:weakBar];
      if (index == 1) {
        [[VIStore sharedStore] setSavesPasswords:NO forSite:site];
        return;
      }
      Say(PasswordStore::Get().Keep(kept, word)
              ? L(@"Password saved")
              : L(@"Couldn’t save the password"));
    };
    [[VIBrowserController sharedController] showInfoBar:bar];
  }

  void KeptUnasked(content::WebContents* contents,
                   const Login& login) override {
    Say(L(@"Password saved"));
  }

  void AtHand(content::WebContents* contents,
              const PasswordPage& page,
              const std::vector<Login>& logins,
              bool can_make_one) override {
    [[VIKeyButton shared] showOver:contents
                              page:page
                            logins:logins
                          makesOne:can_make_one];
  }
};

}  // namespace

// --- The key over the keyboard ----------------------------------------------

@implementation VIKeyButton {
  // The page's view whose keyboard has it.
  __weak UIView* _view;
  PasswordPage _page;
  std::vector<Login> _logins;
  BOOL _makesOne;
  base::WeakPtr<content::WebContents> _contents;
}

+ (VIKeyButton*)shared {
  static VIKeyButton* button = [[VIKeyButton alloc] init];
  return button;
}

- (void)showOver:(content::WebContents*)contents
            page:(const PasswordPage&)page
          logins:(const std::vector<Login>&)logins
        makesOne:(BOOL)makesOne {
  UIView* view = nil;
  for (UIView* one in contents->GetNativeView().Get().subviews) {
    if ([one respondsToSelector:@selector(setEmbedderAccessoryItems:)]) {
      view = one;
    }
  }
  if (_view && _view != view) {
    [_view setEmbedderAccessoryItems:nil];
  }
  _view = view;
  _page = page;
  _logins = logins;
  _makesOne = makesOne;
  _contents = contents->GetWeakPtr();
  if (logins.empty() && !makesOne) {
    [view setEmbedderAccessoryItems:nil];
    return;
  }
  NSString* title = makesOne               ? L(@"Strong password")
                    : logins.size() == 1   ? NameText(logins[0])
                                           : L(@"Passwords");
  UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
  UIFont* font = [UIFont boldSystemFontOfSize:14];
  const CGFloat most = VIIsPad() ? 320 : 164;
  const CGFloat width =
      MIN(most, ceil([title sizeWithFont:font].width) + 20 + 26);
  button.frame = CGRectMake(0, 0, width, 32);
  button.titleLabel.font = font;
  button.titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
  [button setTitle:title forState:UIControlStateNormal];
  [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
  [button setImage:VIIconImage(VIIconKey, 18, [UIColor whiteColor])
          forState:UIControlStateNormal];
  button.titleEdgeInsets = UIEdgeInsetsMake(0, 6, 0, 0);
  button.contentEdgeInsets = UIEdgeInsetsMake(0, 8, 0, 8);
  [button setBackgroundImage:VIButtonImage(YES, NO)
                    forState:UIControlStateNormal];
  [button setBackgroundImage:VIButtonImage(YES, YES)
                    forState:UIControlStateHighlighted];
  [button addTarget:self
                action:@selector(tapped)
      forControlEvents:UIControlEventTouchUpInside];
  [view setEmbedderAccessoryItems:@[ [[UIBarButtonItem alloc]
                                      initWithCustomView:button] ]];
}

- (void)tapped {
  if (_makesOne) {
    if (_contents) {
      Passwords::Get().MakeOne(_contents.get(), _page);
    }
    return;
  }
  if (_logins.size() == 1) {
    Passwords::Get().FillIn(_page, _logins[0]);
    return;
  }
  // (The interface's own menu, over the page: a sheet of UIKit's would be behind
  // the keyboard before iOS 8, or take the focus from the field.)
  NSMutableArray* names = [NSMutableArray array];
  for (const Login& login : _logins) {
    NSString* name = NameText(login);
    [names addObject:login.site == _page.site
                         ? name
                         : [NSString stringWithFormat:@"%@ (%@)", name,
                                                      SiteText(login.site)]];
  }
  UIView* view = _view;
  const PasswordPage page = _page;
  const std::vector<Login> logins = _logins;
  [[VIBrowserController sharedController]
      showContextMenuAt:CGPointMake(CGRectGetMidX(view.bounds),
                                    CGRectGetMaxY(view.bounds))
                 ofView:view
                  title:nil
               commands:names
                 chosen:^(NSUInteger index) {
                   if (index < logins.size()) {
                     Passwords::Get().FillIn(page, logins[index]);
                   }
                 }];
}

@end

// --- A server's own question ------------------------------------------------

@interface VISignInQuestion : NSObject <UIAlertViewDelegate>
@end

@implementation VISignInQuestion {
  UIAlertView* _alert;
  void (^_answer)(NSString* name, NSString* password);
}

// (An alert does not hold its delegate.)
static NSMutableArray* g_questions;

- (void)askFor:(NSString*)site
       message:(NSString*)message
          name:(NSString*)name
      password:(NSString*)password
        answer:(void (^)(NSString* name, NSString* password))answer {
  if (!g_questions) {
    g_questions = [[NSMutableArray alloc] init];
  }
  [g_questions addObject:self];
  _answer = [answer copy];
  _alert = [[UIAlertView alloc] initWithTitle:site
                                      message:message
                                     delegate:self
                            cancelButtonTitle:L(@"Cancel")
                            otherButtonTitles:L(@"Sign in"), nil];
  _alert.alertViewStyle = UIAlertViewStyleLoginAndPasswordInput;
  UITextField* name_field = [_alert textFieldAtIndex:0];
  name_field.placeholder = L(@"User name");
  name_field.text = name;
  name_field.autocapitalizationType = UITextAutocapitalizationTypeNone;
  name_field.autocorrectionType = UITextAutocorrectionTypeNo;
  UITextField* password_field = [_alert textFieldAtIndex:1];
  password_field.placeholder = L(@"Password");
  password_field.text = password;
  [_alert show];
}

- (void)alertView:(UIAlertView*)alert
    didDismissWithButtonIndex:(NSInteger)button {
  const BOOL cancelled = button == alert.cancelButtonIndex;
  [self answered:cancelled ? nil : [alert textFieldAtIndex:0].text ?: @""
        password:[alert textFieldAtIndex:1].text ?: @""];
}

// (By the system: a call comes in.)
- (void)alertViewCancel:(UIAlertView*)alert {
  [self answered:nil password:nil];
}

- (void)answered:(NSString*)name password:(NSString*)password {
  void (^answer)(NSString*, NSString*) = _answer;
  _answer = nil;
  _alert.delegate = nil;
  [g_questions removeObject:self];
  if (answer) {
    answer(name, password);
  }
}

// Nobody waits for it any more.
- (void)giveUp {
  _answer = nil;
  _alert.delegate = nil;
  [_alert dismissWithClickedButtonIndex:_alert.cancelButtonIndex animated:YES];
  [g_questions removeObject:self];
}

@end

namespace {

class SignIn : public content::LoginDelegate {
 public:
  SignIn(const net::AuthChallengeInfo& challenge,
         content::WebContents* contents,
         bool first,
         LoginAuthRequiredCallback answer)
      : answer_(std::move(answer)) {
    login_.site = challenge.challenger.GetURL();
    // (What it calls itself may be nothing; a page's form has nothing here.)
    login_.realm = challenge.realm.empty() ? "-" : challenge.realm;
    keeps_ = !challenge.is_proxy;
    if (contents) {
      contents_ = contents->GetWeakPtr();
      Passwords::Get().AskedAgain(contents);
    }
    std::u16string name, password;
    base::Time used;
    for (const Login& kept : PasswordStore::Get().Logins()) {
      if (kept.site == login_.site && kept.realm == login_.realm &&
          kept.used >= used) {
        name = kept.username;
        password = PasswordStore::Get().PasswordOf(kept);
        used = kept.used;
      }
    }
    NSMutableArray* lines = [NSMutableArray array];
    if (!first) {
      [lines addObject:L(@"Wrong user name or password.")];
    }
    [lines addObject:challenge.is_proxy
                         ? L(@"The proxy server requires a user name and "
                             @"password.")
                         : L(@"This site requires a user name and password.")];
    if (!challenge.realm.empty()) {
      // (The server's words, and shown as such.)
      NSString* realm = base::SysUTF8ToNSString(challenge.realm);
      if (realm.length > 80) {
        realm = [realm substringToIndex:80];
      }
      [lines addObject:[NSString stringWithFormat:@"“%@”", realm]];
    }
    question_ = [[VISignInQuestion alloc] init];
    base::WeakPtr<SignIn> self = weak_.GetWeakPtr();
    [question_ askFor:SiteText(login_.site)
              message:[lines componentsJoinedByString:@"\n"]
                 name:Text(name)
             password:Text(password)
               answer:^(NSString* given, NSString* word) {
                 if (self) {
                   self->Answered(given, word);
                 }
               }];
  }

  ~SignIn() override { [question_ giveUp]; }

 private:
  void Answered(NSString* name, NSString* password) {
    question_ = nil;
    if (!name) {
      std::move(answer_).Run(std::nullopt);
      return;
    }
    login_.username = base::SysNSStringToUTF16(name);
    login_.used = base::Time::Now();
    const std::u16string word = base::SysNSStringToUTF16(password);
    if (keeps_ && contents_) {
      Passwords::Get().Answered(contents_.get(), login_, word);
    }
    // (This may be gone when it returns.)
    std::move(answer_).Run(net::AuthCredentials(login_.username, word));
  }

  Login login_;
  bool keeps_ = true;
  base::WeakPtr<content::WebContents> contents_;
  LoginAuthRequiredCallback answer_;
  VISignInQuestion* __strong question_;
  base::WeakPtrFactory<SignIn> weak_{this};
};

}  // namespace

namespace venetium {

void StartPasswords() {
  static base::NoDestructor<Client> client;
  Passwords::Get().SetClient(client.get());
}

std::unique_ptr<content::LoginDelegate> AskToSignIn(
    const net::AuthChallengeInfo& challenge,
    content::WebContents* contents,
    bool first,
    content::LoginDelegate::LoginAuthRequiredCallback answer) {
  return std::make_unique<SignIn>(challenge, contents, first,
                                  std::move(answer));
}

}  // namespace venetium

// --- One of them ------------------------------------------------------------

// A sign-in, looked at or changed; or a new one put in.
@interface VIPasswordPage : UITableViewController <UITextFieldDelegate>
- (instancetype)initWithLogin:(const Login*)login;
@end

@implementation VIPasswordPage {
  std::optional<Login> _login;
  UITextField* _site;
  UITextField* _name;
  UITextField* _password;
  BOOL _shown;
}

- (instancetype)initWithLogin:(const Login*)login {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    if (login) {
      _login = *login;
    }
    self.title = login ? SiteText(login->site) : L(@"New password");
    _site = [self fieldNamed:@"example.com"];
    _site.keyboardType = UIKeyboardTypeURL;
    _name = [self fieldNamed:L(@"User name")];
    _name.keyboardType = UIKeyboardTypeEmailAddress;
    _password = [self fieldNamed:L(@"Password")];
    _password.secureTextEntry = YES;
    if (login) {
      _site.text = base::SysUTF8ToNSString(login->site.spec());
      _site.enabled = NO;
      _name.text = Text(login->username);
      // (Its password is not here until it is asked for.)
      _password.text = @"••••••••";
      _password.enabled = NO;
    } else {
      _shown = YES;
      _password.secureTextEntry = NO;
    }
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:L(@"Save")
                                         style:UIBarButtonItemStyleDone
                                        target:self
                                        action:@selector(save)];
    [self changed];
  }
  return self;
}

- (UITextField*)fieldNamed:(NSString*)placeholder {
  UITextField* field = [[UITextField alloc] init];
  field.placeholder = placeholder;
  field.font = [UIFont systemFontOfSize:16];
  field.textColor = [VIPalette current].text;
  field.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
  field.autocapitalizationType = UITextAutocapitalizationTypeNone;
  field.autocorrectionType = UITextAutocorrectionTypeNo;
  field.spellCheckingType = UITextSpellCheckingTypeNo;
  field.clearButtonMode = UITextFieldViewModeWhileEditing;
  field.returnKeyType = UIReturnKeyDone;
  field.delegate = self;
  [field addTarget:self
                action:@selector(changed)
      forControlEvents:UIControlEventEditingChanged];
  return field;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
}

- (GURL)siteTyped {
  std::string text = base::SysNSStringToUTF8(Trimmed(_site.text));
  if (text.find("://") == std::string::npos) {
    text = "https://" + text;
  }
  const GURL url(text);
  return url.is_valid() && url.SchemeIsHTTPOrHTTPS() && url.has_host()
             ? url.GetWithEmptyPath()
             : GURL();
}

- (void)changed {
  const BOOL whole = [self siteTyped].is_valid() && _password.text.length > 0;
  const BOOL other =
      !_login || _shown || ![_name.text isEqualToString:Text(_login->username)];
  self.navigationItem.rightBarButtonItem.enabled = whole && other;
}

- (BOOL)textFieldShouldReturn:(UITextField*)field {
  [field resignFirstResponder];
  return NO;
}

- (std::u16string)password {
  return _shown || !_login ? base::SysNSStringToUTF16(_password.text)
                           : PasswordStore::Get().PasswordOf(*_login);
}

- (void)save {
  Login login = _login.value_or(Login());
  if (!_login) {
    login.site = [self siteTyped];
    login.used = base::Time::Now();
  }
  login.username = base::SysNSStringToUTF16(Trimmed(_name.text));
  const std::u16string password = [self password];
  if (password.empty() || !PasswordStore::Get().Keep(login, password)) {
    Say(L(@"Couldn’t save the password"));
    return;
  }
  // (Another name is another sign-in: the old one goes.)
  if (_login && !login.Is(*_login)) {
    PasswordStore::Get().Remove(*_login);
  }
  Say(L(@"Password saved"));
  [self.navigationController popViewControllerAnimated:YES];
}

- (void)show {
  AskForOwner(^{
    self->_shown = YES;
    self->_password.text = Text(PasswordStore::Get().PasswordOf(*self->_login));
    self->_password.secureTextEntry = NO;
    self->_password.enabled = YES;
    [self changed];
    [self.tableView reloadData];
  });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return _login ? 3 : 1;
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  return section == 0 ? 3 : section == 1 ? (_shown ? 2 : 3) : 1;
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  UITableViewCell* cell =
      [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                             reuseIdentifier:nil];
  cell.textLabel.font = [UIFont systemFontOfSize:16];
  VIPaintCell(cell);
  if (path.section == 0) {
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UITextField* fields[] = {_site, _name, _password};
    NSString* names[] = {L(@"Site"), L(@"User name"), L(@"Password")};
    UITextField* field = fields[path.row];
    const CGRect bounds = cell.contentView.bounds;
    UILabel* label =
        [[UILabel alloc] initWithFrame:CGRectMake(12, 0, 96, bounds.size.height)];
    label.autoresizingMask = UIViewAutoresizingFlexibleHeight;
    label.text = names[path.row];
    label.font = [UIFont systemFontOfSize:13];
    label.numberOfLines = 2;
    label.textColor = [VIPalette current].secondaryText;
    label.backgroundColor = [UIColor clearColor];
    [cell.contentView addSubview:label];
    field.frame =
        CGRectMake(112, 0, bounds.size.width - 112 - 8, bounds.size.height);
    field.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [cell.contentView addSubview:field];
    return cell;
  }
  NSString* title = path.section == 2 ? L(@"Delete")
                    : path.row == 0   ? L(@"Copy user name")
                    : path.row == 1   ? L(@"Copy password")
                                      : L(@"Show password");
  cell.textLabel.text = title;
  cell.textLabel.textColor =
      path.section == 2 ? [UIColor colorWithRed:0.85 green:0.19 blue:0.15 alpha:1]
                        : [VIPalette current].accent;
  return cell;
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  if (path.section == 0) {
    return;
  }
  if (path.section == 2) {
    const Login login = *_login;
    VIShowSheet(nil, @[ L(@"Delete the password") ], 0, table,
                [table rectForRowAtIndexPath:path], ^(NSUInteger) {
                  PasswordStore::Get().Remove(login);
                  [self.navigationController popViewControllerAnimated:YES];
                });
    return;
  }
  if (path.row == 0) {
    [UIPasteboard generalPasteboard].string = _name.text;
    Say(L(@"User name copied"));
  } else if (path.row == 1) {
    AskForOwner(^{
      CopyPassword(Text([self password]));
    });
  } else {
    [self show];
  }
}

@end

// --- All of them ------------------------------------------------------------

@interface VIPasswordList : UITableViewController <UISearchBarDelegate>
@end

namespace {

enum ListSection {
  kSwitches,
  kSaved,
  kMore,
  kNever,
  kListSections,
};

}  // namespace

@implementation VIPasswordList {
  std::vector<Login> _logins;
  NSString* _sought;
}

- (instancetype)init {
  if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
    self.title = L(@"Passwords");
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  VIPaintTable(self.tableView);
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  [self reload];
}

- (void)reload {
  const std::vector<Login>& all = PasswordStore::Get().Logins();
  _logins.clear();
  for (const Login& login : all) {
    NSString* text = [NSString stringWithFormat:@"%@ %@", SiteText(login.site),
                                                Text(login.username)];
    if (!_sought.length ||
        [text rangeOfString:_sought options:NSCaseInsensitiveSearch].location !=
            NSNotFound) {
      _logins.push_back(login);
    }
  }
  std::ranges::sort(_logins, [](const Login& a, const Login& b) {
    const NSComparisonResult order =
        [SiteText(a.site) localizedCaseInsensitiveCompare:SiteText(b.site)];
    return order != NSOrderedSame ? order == NSOrderedAscending
                                  : a.username < b.username;
  });
  if (all.size() >= kSearchedFrom && !self.tableView.tableHeaderView) {
    UISearchBar* bar =
        [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    bar.placeholder = L(@"Site or user name");
    bar.delegate = self;
    bar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    bar.autocorrectionType = UITextAutocorrectionTypeNo;
    if ([VIPalette current].dark) {
      bar.barStyle = UIBarStyleBlack;
    }
    self.tableView.tableHeaderView = bar;
  }
  [self.tableView reloadData];
}

- (void)searchBar:(UISearchBar*)bar textDidChange:(NSString*)text {
  _sought = [text copy];
  [self reload];
}

- (void)searchBarSearchButtonClicked:(UISearchBar*)bar {
  [bar resignFirstResponder];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)table {
  return [[VIStore sharedStore] sitesWithoutPasswords].count ? kListSections
                                                             : kNever;
}

- (NSInteger)tableView:(UITableView*)table
    numberOfRowsInSection:(NSInteger)section {
  switch (section) {
    case kSwitches:
      return 2;
    case kSaved:
      return _logins.size();
    case kMore:
      return 3;
    default:
      return [[VIStore sharedStore] sitesWithoutPasswords].count;
  }
}

- (NSString*)tableView:(UITableView*)table
    titleForHeaderInSection:(NSInteger)section {
  return section == kSaved   ? L(@"Saved passwords")
         : section == kNever ? L(@"Never save for")
                             : nil;
}

- (NSString*)tableView:(UITableView*)table
    titleForFooterInSection:(NSInteger)section {
  if (section == kSaved && _logins.empty()) {
    return _sought.length ? L(@"Nothing found")
                          : L(@"None yet. When you sign in to a site, "
                              @"Venetium offers to save the password.");
  }
  if (section == kMore) {
    return L(@"Passwords are encrypted in the device’s keychain. You can "
             @"import a CSV file exported from Chrome or another browser.");
  }
  return nil;
}

- (UITableViewCell*)tableView:(UITableView*)table
        cellForRowAtIndexPath:(NSIndexPath*)path {
  VIPalette* palette = [VIPalette current];
  UITableViewCell* cell = [[UITableViewCell alloc]
        initWithStyle:path.section == kSaved ? UITableViewCellStyleSubtitle
                                             : UITableViewCellStyleDefault
      reuseIdentifier:nil];
  cell.textLabel.font = [UIFont systemFontOfSize:16];
  VIPaintCell(cell);
  switch (path.section) {
    case kSwitches: {
      VIStore* store = [VIStore sharedStore];
      cell.selectionStyle = UITableViewCellSelectionStyleNone;
      cell.textLabel.numberOfLines = 2;
      cell.textLabel.text = path.row == 0 ? L(@"Offer to save passwords")
                                          : L(@"Fill in passwords");
      UIControl<VIOnOff>* toggle = VINewSwitch();
      toggle.on = path.row == 0 ? store.offersToSavePasswords
                                : store.fillsInPasswords;
      toggle.tag = path.row;
      [toggle addTarget:self
                    action:@selector(toggled:)
          forControlEvents:UIControlEventValueChanged];
      cell.accessoryView = toggle;
      break;
    }
    case kSaved: {
      const Login& login = _logins[path.row];
      cell.textLabel.text = SiteText(login.site);
      cell.detailTextLabel.font = [UIFont systemFontOfSize:13];
      cell.detailTextLabel.text = NameText(login);
      cell.imageView.image = [[VISiteIcons sharedIcons]
          iconOf:base::SysUTF8ToNSString(login.site.spec())
            size:20];
      cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
      break;
    }
    case kMore: {
      NSString* titles[] = {L(@"Add a password"), L(@"Import from a file"),
                            L(@"Export to a file")};
      cell.textLabel.text = titles[path.row];
      cell.textLabel.textColor = palette.accent;
      if (path.row == 2 && PasswordStore::Get().Logins().empty()) {
        cell.textLabel.textColor = palette.disabledIcon;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
      }
      break;
    }
    default:
      cell.selectionStyle = UITableViewCellSelectionStyleNone;
      cell.textLabel.text = [[[VIStore sharedStore] sitesWithoutPasswords]
          objectAtIndex:path.row];
  }
  return cell;
}

- (void)toggled:(UIControl<VIOnOff>*)toggle {
  if (toggle.tag == 0) {
    [VIStore sharedStore].offersToSavePasswords = toggle.on;
  } else {
    [VIStore sharedStore].fillsInPasswords = toggle.on;
  }
}

- (void)tableView:(UITableView*)table didSelectRowAtIndexPath:(NSIndexPath*)path {
  [table deselectRowAtIndexPath:path animated:YES];
  if (path.section == kSaved) {
    [self.navigationController
        pushViewController:[[VIPasswordPage alloc]
                               initWithLogin:&_logins[path.row]]
                  animated:YES];
    return;
  }
  if (path.section != kMore) {
    return;
  }
  if (path.row == 0) {
    [self.navigationController
        pushViewController:[[VIPasswordPage alloc] initWithLogin:nullptr]
                  animated:YES];
  } else if (path.row == 1) {
    VIChooseFile(self.navigationController, L(@"Import from a file"),
                 @[ @"csv", @"txt" ], ^(NSString* file) {
                   [self readFile:file];
                 });
  } else if (!PasswordStore::Get().Logins().empty()) {
    VIShowSheet(L(@"Anyone who opens this file can read your passwords. "
                  @"Delete it when you no longer need it."),
                @[ L(@"Export to a file") ], 0, table,
                [table rectForRowAtIndexPath:path], ^(NSUInteger) {
                  AskForOwner(^{
                    [self writeFile];
                  });
                });
  }
}

- (void)readFile:(NSString*)file {
  const int read =
      PasswordStore::Get().ReadFile(base::SysNSStringToUTF8(file));
  [self reload];
  if (read < 0) {
    Say(L(@"This file contains no passwords"));
    return;
  }
  Say([NSString stringWithFormat:L(@"Passwords imported: %d"), read]);
  if (read > 0) {
    // (It has them for everybody to read.)
    const CGRect bounds = self.tableView.bounds;
    VIShowSheet(L(@"The passwords are in Venetium now. Anyone who opens the "
                  @"file can still read them."),
                @[ L(@"Delete the file") ], 0, self.tableView,
                CGRectMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds), 1, 1),
                ^(NSUInteger) {
                  [[NSFileManager defaultManager] removeItemAtPath:file
                                                             error:nil];
                });
  }
}

- (void)writeFile {
  NSFileManager* files = [NSFileManager defaultManager];
  NSString* folder = [VIStore sharedStore].downloadFolder;
  [files createDirectoryAtPath:folder
      withIntermediateDirectories:YES
                       attributes:nil
                            error:nil];
  NSString* path =
      [folder stringByAppendingPathComponent:@"Venetium Passwords.csv"];
  Say(PasswordStore::Get().WriteFile(base::SysNSStringToUTF8(path))
          ? [NSString stringWithFormat:L(@"Saved to %@"), path]
          : L(@"Couldn’t write the file"));
}

- (BOOL)tableView:(UITableView*)table
    canEditRowAtIndexPath:(NSIndexPath*)path {
  return path.section == kSaved || path.section == kNever;
}

- (NSString*)tableView:(UITableView*)table
    titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath*)path {
  return L(@"Delete");
}

- (void)tableView:(UITableView*)table
    commitEditingStyle:(UITableViewCellEditingStyle)style
     forRowAtIndexPath:(NSIndexPath*)path {
  if (style != UITableViewCellEditingStyleDelete) {
    return;
  }
  if (path.section == kSaved) {
    PasswordStore::Get().Remove(_logins[path.row]);
  } else {
    [[VIStore sharedStore]
        setSavesPasswords:YES
                  forSite:[[[VIStore sharedStore] sitesWithoutPasswords]
                              objectAtIndex:path.row]];
  }
  [self reload];
}

@end

UIViewController* VIPasswords() {
  return [[VIPasswordList alloc] init];
}

#pragma clang diagnostic pop
