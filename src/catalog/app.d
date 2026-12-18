module catalog.app;

import std.algorithm : canFind, filter, map, sort;
import std.array : array, join, replace;
import std.ascii : isAlphaNum;
import std.json : JSONType, JSONValue, parseJSON;
import std.string : strip, toLower;
import std.uni : icmp;

import net.http : ErrorHandler;

struct Author
{
	string name;
	string url;
}

struct Link
{
	string type;
	string url;
}

struct CatalogApp
{
	string id;
	string name;
	/// Plain text, with paragraphs on lines of their own
	string description;
	string summary;
	string license;
	string glibcRequired;
	string[] categories;
	Author[] authors;
	Link[] links;
	string iconUrl;
	string[] screenshotUrls;
	string searchText;
	
	string linkUrl(string type) const
	{
		foreach (link; links)
		{
			if (link.type == type)
			{
				return link.url;
			}
		}
		
		return null;
	}
	
	string websiteUrl() const
	{
		static immutable string[2][] codeHosts = [
			["GitHub", "https://github.com/"],
			["GitLab", "https://gitlab.com/"],
			["Codeberg", "https://codeberg.org/"],
		];
		
		foreach (link; links)
		{
			foreach (host; codeHosts)
			{
				if (link.type == host[0])
				{
					return link.url.canFind("://") ? link.url : host[1] ~ link.url;
				}
			}
		}
		
		string download = linkUrl("Download");
		
		return download !is null ? download : catalogPageUrl;
	}
	
	string catalogPageUrl() const
	{
		return "https://appimage.github.io/" ~ id ~ "/";
	}
	
	string authorNames() const
	{
		return authors.map!(author => author.name).join(", ");
	}
}

final class Catalog
{
	enum feedUrl = "https://appimage.github.io/feed.json";
	private enum databaseUrl = "https://appimage.github.io/database/";
	
	static void parseAsync(immutable(ubyte)[] feed, void delegate(CatalogApp[] apps) onApps, ErrorHandler onError)
	{
		import core.thread : Thread;
		import glib.global : idleAdd;
		import glib.types : PRIORITY_DEFAULT;
		
		new Thread({
			CatalogApp[] apps;
			string error;
			
			try
			{
				apps = parse(feed);
			}
			catch (Exception parseError)
			{
				error = parseError.msg;
			}
			idleAdd(PRIORITY_DEFAULT, () {
				if (error !is null)
				{
					onError(error);
				}
				else
				{
					onApps(apps);
				}
				
				return false;
			});
		}).start();
	}
	
	static CatalogApp[] parse(const(ubyte)[] feed)
	{
		import std.stdio : stderr;
		
		CatalogApp[] apps;
		
		foreach (item; parseJSON(cast(const(char)[]) feed)["items"].array)
		{
			// One broken entry costs that app only, never the whole catalog
			try
			{
				apps ~= readApp(item);
			}
			catch (Exception error)
			{
				stderr.writeln("A catalog entry was skipped: ", error.msg);
			}
		}
		// People look for "almojarife" among the A's, not after "Znax"
		apps.sort!((a, b) => icmp(a.name, b.name) < 0);
		
		return apps;
	}
	
	private static CatalogApp readApp(JSONValue item)
	{
		CatalogApp app;
		
		app.id = text(item, "name");
		app.name = displayName(app.id);
		app.description = plainText(text(item, "description"));
		app.summary = app.description.replace("\n", " ");
		app.license = text(item, "license");
		app.glibcRequired = text(item, "glibc_required");
		app.categories = list(item, "categories").map!(category => category.str).array;
		app.authors = list(item, "authors").map!(author => Author(text(author, "name"), text(author, "url"))).array;
		app.links = list(item, "links").map!(link => Link(text(link, "type"), text(link, "url"))).array;
		
		auto icons = list(item, "icons");
		
		app.iconUrl = icons.length ? databaseUrl ~ icons[0].str : null;
		app.screenshotUrls = list(item, "screenshots")
			.map!(screenshot => screenshot.str)
			.map!(path => path.canFind("://") ? path : databaseUrl ~ path)
			.array;
		app.searchText = [app.name, app.description, app.authorNames, app.categories.join(" ")].join(" ").toLower;
		
		return app;
	}
	
	private static string displayName(string id)
	{
		auto words = id.replace("_", " ");
		size_t first = 0;
		size_t last = words.length;
		
		while (first < last && !isAlphaNum(words[first]) && words[first] < 0x80)
		{
			first++;
		}
		while (last > first && !isAlphaNum(words[last - 1]) && words[last - 1] < 0x80)
		{
			last--;
		}
		
		return first < last ? words[first .. last].strip : id;
	}
	
	static string plainText(string html)
	{
		import std.regex : ctRegex, replaceAll;
		
		enum lineBreaks = ctRegex!(`<\s*(br|/p|/li|/h\d|/div)\s*/?>`, "i");
		enum listItems = ctRegex!(`<\s*li[^>]*>`, "i");
		enum tags = ctRegex!(`<[^>]*>`);
		enum paragraphs = ctRegex!(`\n[ \t\r]*\n`);
		enum spaces = ctRegex!(`[ \t\r\n]+`);
		enum breaks = ctRegex!(`\s*(\x00\s*)+`);
		enum entities = ctRegex!(`&(#?\w+);`);
		
		// Paragraphs and line breaks become a marker first, since every other line end in HTML only wraps text
		string plain = html.replaceAll(paragraphs, "\x00").replaceAll(lineBreaks, "\x00").replaceAll(listItems, "\x00- ").replaceAll(tags, "");
		
		plain = plain.replaceAll!(entity => decodeEntity(entity[1], entity[0]))(entities);
		
		return plain.replaceAll(spaces, " ").replaceAll(breaks, "\n").strip;
	}
	
	private static string decodeEntity(string name, string original)
	{
		import std.conv : to;
		import std.utf : encode;
		
		static immutable string[2][] named = [["amp", "&"], ["lt", "<"], ["gt", ">"], ["quot", "\""], ["apos", "'"], ["nbsp", " "]];
		
		foreach (entry; named)
		{
			if (name == entry[0])
			{
				return entry[1];
			}
		}
		if (name.length > 1 && name[0] == '#')
		{
			try
			{
				dchar character = name[1] == 'x' ? name[2 .. $].to!uint(16) : name[1 .. $].to!uint;
				char[4] buffer;
				
				return buffer[0 .. encode(buffer, character)].idup;
			}
			catch (Exception)
			{
				return original;
			}
		}
		
		return original;
	}
	
	private static string text(JSONValue item, string key)
	{
		auto value = key in item;
		
		if (value is null || value.type != JSONType.string)
		{
			return null;
		}
		
		return value.str;
	}
	
	private static JSONValue[] list(JSONValue item, string key)
	{
		auto value = key in item;
		
		if (value is null || value.type != JSONType.array)
		{
			return null;
		}
		
		return value.array.filter!(entry => entry.type != JSONType.null_).array;
	}
}

unittest
{
	assert(Catalog.plainText("<p>One &amp; two</p><p>Three</p>") == "One & two\nThree");
	assert(Catalog.plainText("<ul><li>A</li><li>B</li></ul>") == "- A\n- B");
	assert(Catalog.plainText("Wrapped\nline") == "Wrapped line");
	assert(Catalog.plainText("Line<br/>break") == "Line\nbreak");
	assert(Catalog.plainText("&#233;&#x41;&bogus;&#xZZ;") == "éA&bogus;&#xZZ;");
}
