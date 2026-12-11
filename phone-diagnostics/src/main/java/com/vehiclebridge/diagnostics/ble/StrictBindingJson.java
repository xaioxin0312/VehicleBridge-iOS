package com.vehiclebridge.diagnostics.ble;

import java.util.HashSet;
import java.util.Set;

/** RFC 8259 lexical validation before either Android or JSON-java's permissive parser. */
final class StrictBindingJson {
    private final String text;
    private int at;
    private StrictBindingJson(String text) { this.text = text; }
    static void validate(String text) {
        StrictBindingJson parser = new StrictBindingJson(text);
        parser.space();
        if (parser.at == text.length() || text.charAt(parser.at) != '{') parser.bad();
        parser.value(0); parser.space();
        if (parser.at != text.length()) parser.bad();
    }
    private void value(int depth) {
        if (depth > 16) bad();
        space(); if (at == text.length()) bad();
        char c = text.charAt(at);
        if (c == '{') {
            at++; space(); Set<String> names = new HashSet<>();
            if (take('}')) return;
            do {
                space(); String name = string();
                if (!names.add(name)) bad();
                space(); require(':'); value(depth + 1); space();
                if (take('}')) return;
                require(',');
            } while (true);
        } else if (c == '[') {
            at++; space(); if (take(']')) return;
            do { value(depth + 1); space(); if (take(']')) return; require(','); } while (true);
        } else if (c == '"') string();
        else if (c == 't') literal("true");
        else if (c == 'f') literal("false");
        else if (c == 'n') literal("null");
        else number();
    }
    private String string() {
        require('"'); StringBuilder result = new StringBuilder();
        while (at < text.length()) {
            char c = text.charAt(at++);
            if (c == '"') return result.toString();
            if (c < 0x20) bad();
            if (c != '\\') { result.append(c); continue; }
            if (at == text.length()) bad();
            char escaped = text.charAt(at++);
            if (escaped == '"' || escaped == '\\' || escaped == '/') result.append(escaped);
            else if (escaped == 'b') result.append('\b');
            else if (escaped == 'f') result.append('\f');
            else if (escaped == 'n') result.append('\n');
            else if (escaped == 'r') result.append('\r');
            else if (escaped == 't') result.append('\t');
            else if (escaped == 'u') {
                if (text.length() - at < 4) bad();
                int code = 0;
                for (int i = 0; i < 4; i++) {
                    char digit = text.charAt(at++);
                    int hex = digit >= '0' && digit <= '9' ? digit - '0'
                            : digit >= 'a' && digit <= 'f' ? digit - 'a' + 10
                            : digit >= 'A' && digit <= 'F' ? digit - 'A' + 10 : -1;
                    if (hex < 0) bad(); code = code * 16 + hex;
                }
                result.append((char) code);
            } else bad();
        }
        bad(); return "";
    }
    private void number() {
        take('-');
        if (!take('0')) digits();
        if (take('.')) digits();
        if (take('e') || take('E')) { if (!take('+')) take('-'); digits(); }
    }
    private void digits() {
        int start = at;
        while (at < text.length() && text.charAt(at) >= '0' && text.charAt(at) <= '9') at++;
        if (start == at) bad();
    }
    private void literal(String value) {
        if (!text.startsWith(value, at)) bad(); at += value.length();
    }
    private void space() { while (at < text.length() && " \t\r\n".indexOf(text.charAt(at)) >= 0) at++; }
    private boolean take(char c) { if (at < text.length() && text.charAt(at) == c) { at++; return true; } return false; }
    private void require(char c) { if (!take(c)) bad(); }
    private void bad() { throw new IllegalArgumentException("Strict JSON object required"); }
}
