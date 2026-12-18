module catalog.details;

import core.time : days;
import std.algorithm : filter, splitter;
import std.array : array;
import std.conv : ConvException, to;
import std.datetime.systime : SysTime;
import std.stdio : stderr;
import std.string : indexOf, strip;

import dyaml : Loader, Node, NodeID, Resolver;

import catalog.app : Catalog;
import net.http : Http;

struct Release
{
	string version_;
	SysTime date;
	/// Plain text, with paragraphs on lines of their own
	string notes;
}

struct AppDetails
{
	string name;
	string desktopName;
	string version_;
	string developer;
	bool isTerminal;
	string[] mimeTypes;
	string homepage;
	string bugTracker;
	string help;
	string donation;
	string description;
	Release latestRelease;
}

alias DetailsHandler = void delegate(AppDetails details);

final class Details
{
	private enum appsUrl = "https://raw.githubusercontent.com/AppImage/appimage.github.io/master/apps/";
	
	/// An app without a readable page in the catalog repository gets no details, and its page keeps the feed's data
	static void load(string id, DetailsHandler onDetails)
	{
		Http.fetchFirst(appsUrl ~ id ~ ".md", 1.days, (ubyte[] page) {
			try
			{
				onDetails(parse(cast(string) page));
			}
			catch (Exception error)
			{
				stderr.writeln("The details of ", id, " could not be read: ", error.msg);
			}
		}, (string error) { stderr.writeln("The details of ", id, " did not load: ", error); });
	}
	
	static AppDetails parse(string page)
	{
		enum marker = "---";
		AppDetails details;
		
		auto start = page.indexOf(marker);
		auto end = start < 0 ? -1 : page.indexOf("\n" ~ marker, start + marker.length);
		
		if (end < 0)
		{
			return details;
		}
		
		auto loader = Loader.fromString(page[start + marker.length .. end]);
		
		// Without implicit types, version 3.10 stays as written and never becomes the number 3.1
		loader.resolver = Resolver.init;
		
		auto root = loader.load();
		
		auto entry = find(root, "desktop", "Desktop Entry");
		
		details.desktopName = text(entry, "Name");
		details.name = details.desktopName;
		details.version_ = text(entry, "X-AppImage-Version");
		details.isTerminal = text(entry, "Terminal") == "true";
		details.mimeTypes = text(entry, "MimeType").splitter(';').filter!(type => type.strip.length).array;
		
		auto appdata = find(root, "appdata");
		string appdataName = text(appdata, "Name");
		
		if (appdataName.length)
		{
			details.name = appdataName;
		}
		details.developer = text(appdata, "DeveloperName");
		details.description = Catalog.plainText(text(appdata, "Description"));
		
		auto urls = find(appdata, "Url");
		
		details.homepage = text(urls, "homepage");
		details.bugTracker = text(urls, "bugtracker");
		details.help = text(urls, "help");
		details.donation = text(urls, "donation");
		details.latestRelease = newestRelease(find(appdata, "Releases"));
		
		return details;
	}
	
	private static Release newestRelease(Node releases)
	{
		Release newest;
		
		if (releases.nodeID != NodeID.sequence)
		{
			return newest;
		}
		foreach (Node release; releases)
		{
			SysTime date;
			
			try
			{
				date = SysTime.fromUnixTime(text(release, "unix-timestamp").to!long);
			}
			catch (ConvException)
			{
				continue;
			}
			if (date > newest.date)
			{
				newest = Release(text(release, "version"), date, Catalog.plainText(text(release, "description")));
			}
		}
		
		return newest;
	}
	
	private static Node find(Node node, string[] path...)
	{
		foreach (key; path)
		{
			if (node.nodeID != NodeID.mapping || !node.containsKey(key))
			{
				return Node.init;
			}
			node = node[key];
		}
		
		return node;
	}
	
	/// A translated value gives its untranslated text, which AppStream keys as C
	private static string text(Node node, string key)
	{
		auto value = find(node, key);
		
		if (value.nodeID == NodeID.mapping)
		{
			value = find(value, "C");
		}
		
		return value.nodeID == NodeID.scalar ? value.get!string.strip : null;
	}
}

unittest
{
	string page = "---\n"
		~ "desktop:\n"
		~ "  Desktop Entry:\n"
		~ "    Name: Frozen-Bubble\n"
		~ "    X-AppImage-Version: 3.10\n"
		~ "    Terminal: true\n"
		~ "    MimeType: text/plain;image/png;\n"
		~ "appdata:\n"
		~ "  Name:\n"
		~ "    C: Frozen Bubble\n"
		~ "  Url:\n"
		~ "    homepage: https://example.com\n"
		~ "  Releases:\n"
		~ "  - version: '1.0'\n"
		~ "    unix-timestamp: 1000\n"
		~ "  - version: '2.0'\n"
		~ "    unix-timestamp: 2000\n"
		~ "    description: <p>Faster</p>\n"
		~ "---\n"
		~ "Text after the front matter\n";
	auto details = Details.parse(page);
	
	assert(details.name == "Frozen Bubble");
	assert(details.desktopName == "Frozen-Bubble");
	assert(details.version_ == "3.10");
	assert(details.isTerminal);
	assert(details.mimeTypes == ["text/plain", "image/png"]);
	assert(details.homepage == "https://example.com");
	assert(details.latestRelease.version_ == "2.0");
	assert(details.latestRelease.notes == "Faster");
	assert(Details.parse("no front matter") == AppDetails.init);
}
