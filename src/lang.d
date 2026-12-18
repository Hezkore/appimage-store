module lang;

import std.algorithm : canFind, filter;
import std.array : array;
import std.conv : to;
import std.string : indexOf, replace, splitLines, strip;

final class Lang
{
	private enum string[] codes = ["en", "sv"];
	private enum string fallback = "en";
	
	private __gshared string[string][string] tables;
	private __gshared string active = fallback;
	
	shared static this()
	{
		static foreach (code; codes)
		{
			tables[code] = parse(import("lang/" ~ code ~ ".conf"));
		}
	}
	
	static string text(Args...)(string key, Args args)
	{
		string value = lookUp(key);
		
		static foreach (i, arg; args)
		{
			value = value.replace("{" ~ to!string(i + 1) ~ "}", to!string(arg));
		}
		
		return value;
	}
	
	static string[] languages()
	{
		return codes;
	}
	
	static string nameOf(string code)
	{
		return tables[code]["language.name"];
	}
	
	static void use(string code)
	{
		import glib.global : getLanguageNames;
		
		active = codes.canFind(code) ? code : (getLanguageNames().filter!(name => codes.canFind(name)).array ~ fallback)[0];
	}
	
	private static string lookUp(string key)
	{
		foreach (code; [active, fallback])
		{
			if (auto value = key in tables[code])
			{
				return *value;
			}
		}
		
		// A key missing from English too shows as itself and stands out
		return key;
	}
	
	/// Reads lines of key=value, where # starts a comment and \n is a line break
	private static string[string] parse(string conf)
	{
		string[string] table;
		
		foreach (line; conf.splitLines)
		{
			string entry = line.strip;
			auto equals = entry.indexOf('=');
			
			if (!entry.length || entry[0] == '#' || equals < 1)
			{
				continue;
			}
			table[entry[0 .. equals].strip] = entry[equals + 1 .. $].replace("\\n", "\n");
		}
		
		return table;
	}
}

unittest
{
	auto table = Lang.parse("# A comment\n\nplain=Text\n  indented=Two words  \nbreak=One\\nTwo\nempty=\n=no key\nno equals");
	
	assert(table["plain"] == "Text");
	assert(table["indented"] == "Two words");
	assert(table["break"] == "One\nTwo");
	assert(table["empty"] == "");
	assert(table.length == 4);
}
