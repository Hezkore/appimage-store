module sources;

import std.algorithm : any, canFind, endsWith;
import std.regex : ctRegex, matchAll;
import std.string : toLower;

import catalog.app : CatalogApp;
import net.address : WebAddress;
import net.http : ErrorHandler;
import sources.codeberg : codebergSource;
import sources.direct : DirectSource;
import sources.github : GitHubSource;
import sources.gitlab : gitlabSource;

alias FoundHandler = void delegate(string url, string fileName);
/// The lookup worked and found no AppImage for this computer, for the reason under a Lang key
alias MissingHandler = void delegate(string reasonKey);

interface Source
{
	bool canFind(const ref CatalogApp app) const;
	void findAppImage(const ref CatalogApp app, FoundHandler onFound, MissingHandler onMissing, ErrorHandler onError);
}

final class Sources
{
	/// A fixed file link may point at an old file. Release lists go first.
	private __gshared Source[] all = [new GitHubSource, codebergSource, gitlabSource, new DirectSource];
	
	static bool canFind(const ref CatalogApp app)
	{
		return all.any!(source => source.canFind(app));
	}
	
	/// A file sent over plain http may be changed on the way
	static void findAppImage(const ref CatalogApp app, FoundHandler onFound, MissingHandler onMissing, ErrorHandler onError)
	{
		auto onHttpsFound = (string url, string fileName) {
			if (WebAddress.parse(url).scheme == "https")
			{
				onFound(url, fileName);
			}
			else
			{
				onMissing("source.not_https");
			}
		};
		
		foreach (source; all)
		{
			if (source.canFind(app))
			{
				source.findAppImage(app, onHttpsFound, onMissing, onError);
				
				return;
			}
		}
		onMissing("source.none");
	}
	
	static bool isAppImageForHost(string fileName)
	{
		version (X86_64)
		{
			static immutable hostNames = ["x86_64", "amd64", "x64"];
		}
		else version (AArch64)
		{
			static immutable hostNames = ["aarch64", "arm64"];
		}
		else version (ARM)
		{
			static immutable hostNames = ["armhf", "armv7l", "armv7"];
		}
		else version (X86)
		{
			static immutable hostNames = ["i686", "i386"];
		}
		
		enum architectures = ctRegex!(`(?:^|[-._ ])(x86_64|amd64|x64|aarch64|arm64|armhf|armv7l|armv7|i686|i386)(?=[-._ ]|$)`, "i");
		
		if (!fileName.toLower.endsWith(".appimage"))
		{
			return false;
		}
		foreach (found; matchAll(fileName, architectures))
		{
			if (!hostNames.canFind(found[1].toLower))
			{
				return false;
			}
		}
		
		return true;
	}
}

version (X86_64) unittest
{
	assert(Sources.isAppImageForHost("App-1.0-x86_64.AppImage"));
	assert(Sources.isAppImageForHost("App.appimage"));
	assert(Sources.isAppImageForHost("App_amd64.AppImage"));
	assert(!Sources.isAppImageForHost("App-1.0-aarch64.AppImage"));
	assert(!Sources.isAppImageForHost("App-x86_64.AppImage.zsync"));
	assert(!Sources.isAppImageForHost("App-x86_64.tar.gz"));
	assert(Sources.isAppImageForHost("Mix64.AppImage"));
}
