# R8 rules for the release build. The libraries that need rules ship their own, except this one.

# argon2kt (NativeArgon2) has no rules of its own. Its C code looks up ByteBufferTarget by name and
# writes its byteBuffer field, which R8 cannot see.
-keep class com.lambdapioneer.argon2kt.** { *; }
