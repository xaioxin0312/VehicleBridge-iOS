package com.vehiclebridge.collector;

import java.util.HashSet;
import java.util.Set;
import org.json.JSONException;
import org.json.JSONObject;
import org.json.JSONTokener;

/** Reject JSON extensions, duplicate keys and trailing values before Android's permissive parser. */
final class HeadUnitJson {
    private final String text;
    private int position;
    private HeadUnitJson(String text) { this.text = text; }
    static JSONObject object(String text) throws JSONException {
        if (text == null) throw new IllegalArgumentException("JSON 缺失");
        HeadUnitJson scan = new HeadUnitJson(text);
        scan.space(); if (scan.peek() != '{') throw new IllegalArgumentException("JSON 根须为对象");
        scan.value(0); scan.space();
        if (scan.position != text.length()) throw new IllegalArgumentException("JSON 含尾随内容");
        return new JSONObject(text);
    }
    private void value(int depth) throws JSONException {
        if (depth > 16) throw new IllegalArgumentException("JSON 嵌套过深");
        space(); char c = peek();
        if (c == '{') {
            position++; space(); Set<String> names = new HashSet<>();
            if (take('}')) return;
            do {
                space(); String name = string();
                if (!names.add(name)) throw new IllegalArgumentException("JSON 字段重复");
                space(); require(':'); value(depth + 1); space();
                if (take('}')) return;
                require(',');
            } while (true);
        } else if (c == '[') {
            position++; space(); if (take(']')) return;
            do { value(depth + 1); space(); if (take(']')) return; require(','); } while (true);
        } else if (c == '"') string();
        else if (c == 't') literal("true");
        else if (c == 'f') literal("false");
        else if (c == 'n') literal("null");
        else number();
    }
    private String string() throws JSONException {
        int start = position; require('"');
        while (position < text.length()) {
            char c = text.charAt(position++);
            if (c == '"') return (String) new JSONTokener(text.substring(start, position)).nextValue();
            if (c < 32) throw new IllegalArgumentException("JSON 字符串含控制符");
            if (c == '\\') {
                if (position == text.length()) throw new IllegalArgumentException("JSON 转义缺失");
                char escape = text.charAt(position++);
                if (escape == 'u') {
                    for (int i = 0; i < 4; i++) if (position >= text.length() || Character.digit(text.charAt(position++), 16) < 0)
                        throw new IllegalArgumentException("JSON Unicode 转义错误");
                } else if ("\"\\/bfnrt".indexOf(escape) < 0) throw new IllegalArgumentException("JSON 转义错误");
            }
        }
        throw new IllegalArgumentException("JSON 字符串未结束");
    }
    private void number() {
        take('-');
        if (!take('0')) { if (peek() < '1' || peek() > '9') throw new IllegalArgumentException("JSON 数字错误"); digits(); }
        if (take('.')) { if (!digit()) throw new IllegalArgumentException("JSON 小数错误"); digits(); }
        if (take('e') || take('E')) { if (!take('+')) take('-'); if (!digit()) throw new IllegalArgumentException("JSON 指数错误"); digits(); }
    }
    private boolean digit() { return peek() >= '0' && peek() <= '9'; }
    private void digits() { while (digit()) position++; }
    private void literal(String value) { if (!text.startsWith(value, position)) throw new IllegalArgumentException("JSON 字面量错误"); position += value.length(); }
    private void space() { while (position < text.length() && " \t\r\n".indexOf(text.charAt(position)) >= 0) position++; }
    private char peek() { return position < text.length() ? text.charAt(position) : '\0'; }
    private boolean take(char expected) { if (peek() != expected) return false; position++; return true; }
    private void require(char expected) { if (!take(expected)) throw new IllegalArgumentException("JSON 结构错误"); }
}
