#include "secret_key.h"

#include <libsecret/secret.h>

struct SecretKeyChannel {
  FlMethodChannel* channel;
};

namespace {

const SecretSchema* KeySchema() {
  static const SecretSchema schema = {
      "dev.ownsemble.ownsemble.SealKey",
      SECRET_SCHEMA_NONE,
      {
          {"data-dir", SECRET_SCHEMA_ATTRIBUTE_STRING},
          {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING},
      },
  };
  return &schema;
}

const gchar* StringArgument(FlValue* args, const char* name) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  FlValue* value = fl_value_lookup_string(args, name);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  return fl_value_get_string(value);
}

// The error's text never goes to Dart: only a code.
void RespondNoService(FlMethodCall* call, GError* error) {
  g_warning("Secret Service: %s", error != nullptr ? error->message : "?");
  fl_method_call_respond_error(call, "no_service", nullptr, nullptr, nullptr);
}

void LookupDone(GObject* source, GAsyncResult* result, gpointer data) {
  FlMethodCall* call = FL_METHOD_CALL(data);
  g_autoptr(GError) error = nullptr;
  gchar* key = secret_password_lookup_finish(result, &error);
  if (error != nullptr) {
    RespondNoService(call, error);
  } else {
    g_autoptr(FlValue) answer =
        key != nullptr ? fl_value_new_string(key) : fl_value_new_null();
    fl_method_call_respond_success(call, answer, nullptr);
  }
  if (key != nullptr) secret_password_free(key);
  g_object_unref(call);
}

void StoreDone(GObject* source, GAsyncResult* result, gpointer data) {
  FlMethodCall* call = FL_METHOD_CALL(data);
  g_autoptr(GError) error = nullptr;
  const gboolean stored = secret_password_store_finish(result, &error);
  if (error != nullptr) {
    RespondNoService(call, error);
  } else {
    g_autoptr(FlValue) answer = fl_value_new_bool(stored);
    fl_method_call_respond_success(call, answer, nullptr);
  }
  g_object_unref(call);
}

void HandleCall(FlMethodChannel* channel, FlMethodCall* call, gpointer data) {
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  const gchar* data_dir = StringArgument(args, "dataDir");
  if (g_strcmp0(method, "readKey") == 0) {
    if (data_dir == nullptr) {
      fl_method_call_respond_error(call, "bad_args", nullptr, nullptr, nullptr);
      return;
    }
    secret_password_lookup(KeySchema(), nullptr, LookupDone,
                           g_object_ref(call), "data-dir", data_dir, nullptr);
  } else if (g_strcmp0(method, "storeKey") == 0) {
    const gchar* key = StringArgument(args, "key");
    if (data_dir == nullptr || key == nullptr) {
      fl_method_call_respond_error(call, "bad_args", nullptr, nullptr, nullptr);
      return;
    }
    g_autofree gchar* label =
        g_strdup_printf("Ownsemble login key (%s)", data_dir);
    secret_password_store(KeySchema(), SECRET_COLLECTION_DEFAULT, label, key,
                          nullptr, StoreDone, g_object_ref(call), "data-dir",
                          data_dir, nullptr);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

}  // namespace

SecretKeyChannel* secret_key_channel_new(FlBinaryMessenger* messenger) {
  auto* self = g_new0(SecretKeyChannel, 1);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(messenger, "ownsemble/linux",
                                        FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, HandleCall, self,
                                            nullptr);
  return self;
}

void secret_key_channel_free(SecretKeyChannel* self) {
  if (self == nullptr) return;
  g_clear_object(&self->channel);
  g_free(self);
}
