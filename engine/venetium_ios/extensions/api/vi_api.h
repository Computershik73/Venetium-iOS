// Copyright 2027 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// chrome.* beyond the core, over the interface's tabs. A function is a plain
// one that takes its call; what its arguments may be the pages' half of
// //extensions has checked against the schemas already.

#ifndef VENETIUM_IOS_EXTENSIONS_API_VI_API_H_
#define VENETIUM_IOS_EXTENSIONS_API_VI_API_H_

#include <memory>
#include <string>
#include <utility>

#include "extensions/browser/extension_function.h"
#include "extensions/browser/extension_function_registry.h"
#include "extensions/browser/extensions_browser_api_provider.h"

namespace venetium {

class Call : public ExtensionFunction {
 public:
  using Handler = ResponseAction (*)(Call&);

  explicit Call(Handler handler) : handler_(handler) {}

  using ExtensionFunction::AlreadyResponded;
  using ExtensionFunction::args;
  using ExtensionFunction::ArgumentList;
  using ExtensionFunction::did_respond;
  using ExtensionFunction::NoArguments;
  using ExtensionFunction::Respond;
  using ExtensionFunction::RespondLater;
  using ExtensionFunction::RespondNow;
  using ExtensionFunction::ResponseValue;
  using ExtensionFunction::WithArguments;

  ResponseAction Done() { return RespondNow(NoArguments()); }
  template <typename T>
  ResponseAction Give(T&& value) {
    return RespondNow(WithArguments(std::forward<T>(value)));
  }
  ResponseAction Fail(std::string error) {
    return RespondNow(Error(std::move(error)));
  }
  ResponseValue Failure(std::string error) { return Error(std::move(error)); }

  // The argument at |index| if it is a dictionary, or an empty one.
  const base::DictValue& Dict(size_t index) const;
  // If it is a number, or |otherwise|.
  int Int(size_t index, int otherwise) const;
  std::string String(size_t index) const;

  // The tab that is numbered by the argument at |index|, or the one in front if
  // there is no number. Null and |error|, if there is none such.
  content::WebContents* Tab(size_t index, std::string* error) const;

 private:
  ~Call() override = default;

  ResponseAction Run() override { return handler_(*this); }

  const Handler handler_;
};

template <Call::Handler handler>
scoped_refptr<ExtensionFunction> NewCall() {
  return base::MakeRefCounted<Call>(handler);
}

template <Call::Handler handler>
void Register(ExtensionFunctionRegistry* registry, const char* name) {
  registry->Register(ExtensionFunctionRegistry::FactoryEntry(
      &NewCall<handler>, name, extensions::functions::UNKNOWN));
}

void RegisterTabs(ExtensionFunctionRegistry* registry);
void RegisterActions(ExtensionFunctionRegistry* registry);
void RegisterMenus(ExtensionFunctionRegistry* registry);
void RegisterCookies(ExtensionFunctionRegistry* registry);
void RegisterNavigations(ExtensionFunctionRegistry* registry);
void RegisterOthers(ExtensionFunctionRegistry* registry);

class ApiFunctions : public extensions::ExtensionsBrowserAPIProvider {
 public:
  void RegisterExtensionFunctions(ExtensionFunctionRegistry* registry) override;
};

}  // namespace venetium

#endif  // VENETIUM_IOS_EXTENSIONS_API_VI_API_H_
