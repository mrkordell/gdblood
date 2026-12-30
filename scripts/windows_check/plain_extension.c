// An extension with one class and no Blood, to tell our errors from Godot's.
#include "gdextension_interface.h"

static GDExtensionInterfaceStringNameNewWithLatin1Chars new_name;
static GDExtensionInterfaceClassdbRegisterExtensionClass6 add_class;
static GDExtensionInterfaceClassdbUnregisterExtensionClass drop_class;
static GDExtensionClassLibraryPtr own_library;
static uint64_t name, parent;

static void initialize(void *data, GDExtensionInitializationLevel level) {
    (void)data;
    if (level != GDEXTENSION_INITIALIZATION_SCENE) return;
    new_name(&name, "PlainThing", 1);
    new_name(&parent, "Node", 1);
    const GDExtensionClassCreationInfo6 info = {.is_abstract = 1, .is_exposed = 1};
    add_class(own_library, &name, &parent, &info);
}

static void deinitialize(void *data, GDExtensionInitializationLevel level) {
    (void)data;
    if (level == GDEXTENSION_INITIALIZATION_SCENE) drop_class(own_library, &name);
}

__declspec(dllexport) GDExtensionBool plain_init(
    GDExtensionInterfaceGetProcAddress get, GDExtensionClassLibraryPtr library, GDExtensionInitialization *out) {
    own_library = library;
    new_name = (GDExtensionInterfaceStringNameNewWithLatin1Chars)get("string_name_new_with_latin1_chars");
    add_class = (GDExtensionInterfaceClassdbRegisterExtensionClass6)get("classdb_register_extension_class6");
    drop_class = (GDExtensionInterfaceClassdbUnregisterExtensionClass)get("classdb_unregister_extension_class");
    out->minimum_initialization_level = GDEXTENSION_INITIALIZATION_SCENE;
    out->initialize = initialize;
    out->deinitialize = deinitialize;
    return 1;
}
