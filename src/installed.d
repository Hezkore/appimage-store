module installed;

import std.algorithm : any, canFind, endsWith, filter;
import std.file : exists, isFile;
import std.path : isAbsolute;
import std.stdio : stderr;
import std.string : toLower;

import gio.app_info : AppInfo;
import gio.app_info_monitor : AppInfoMonitor;
import gio.desktop_app_info : DesktopAppInfo;

final class InstalledApp
{
	DesktopAppInfo entry;
	/// Null when the entry runs an unpacked copy
	string appImagePath;
	/// Null when another tool than AppImage Installer installed the app
	string sourceFile;
	string[] nameKeys;
	
	string removeAction()
	{
		return actionNamed(["uninstall", "remove"]);
	}
	
	string updateAction()
	{
		return actionNamed(["update"]);
	}
	
	/// A removal shows here before the desktop reports it
	bool isPresent()
	{
		return exists(entry.getFilename());
	}
	
	private string actionNamed(string[] names)
	{
		foreach (action; entry.listActions())
		{
			if (names.canFind(action.toLower))
			{
				return action;
			}
		}
		
		return null;
	}
}

final class Installed
{
	private static InstalledApp[] apps;
	private static void delegate()[] listeners;
	private static AppInfoMonitor monitor;
	
	static InstalledApp find(string downloadedFile, const string[] names)
	{
		watch();
		
		auto present = apps.filter!(app => app.isPresent);
		
		foreach (app; present)
		{
			if (downloadedFile.length && app.sourceFile == downloadedFile)
			{
				return app;
			}
		}
		foreach (app; present)
		{
			if (names.any!(name => keyOf(name).length && app.nameKeys.canFind(keyOf(name))))
			{
				return app;
			}
		}
		
		return null;
	}
	
	static void listen(void delegate() onChange)
	{
		listeners ~= onChange;
	}
	
	/// Names differ in case, spaces and dashes, such as "Frozen-Bubble" and "Frozen Bubble"
	static string keyOf(string name)
	{
		import std.conv : to;
		import std.uni : isAlphaNum, toLower;
		
		return name.filter!(character => isAlphaNum(character)).to!string.toLower;
	}
	
	private static void watch()
	{
		if (monitor !is null)
		{
			return;
		}
		monitor = AppInfoMonitor.get();
		monitor.connectChanged(() {
			load();
			foreach (onChange; listeners)
			{
				onChange();
			}
		});
		load();
	}
	
	private static void load()
	{
		apps = null;
		foreach (info; AppInfo.getAll())
		{
			auto entry = cast(DesktopAppInfo) info;
			
			if (entry is null)
			{
				continue;
			}
			
			auto app = new InstalledApp;
			
			app.entry = entry;
			app.appImagePath = appImageRunBy(entry.getCommandline());
			app.sourceFile = installerSourceOf(entry.getFilename());
			if (app.appImagePath is null && app.sourceFile is null)
			{
				continue;
			}
			app.nameKeys = [keyOf(entry.getString("Name")), keyOf(entry.getName())];
			apps ~= app;
		}
	}
	
	static string appImageRunBy(string commandLine)
	{
		import glib.global : shellParseArgv;
		
		string[] arguments;
		
		try
		{
			shellParseArgv(commandLine, arguments);
		}
		catch (Exception)
		{
			return null;
		}
		foreach (argument; arguments)
		{
			if (argument.toLower.endsWith(".appimage"))
			{
				return argument;
			}
		}
		
		return null;
	}
	
	/// AppImage Installer keeps a manifest beside the real file of each entry it writes, which names the installed file
	private static string installerSourceOf(string entryPath)
	{
		import std.file : readText;
		import std.json : JSONType, parseJSON;
		import std.path : buildPath, dirName;
		
		try
		{
			string manifest = buildPath(dirName(realPathOf(entryPath)), "manifest.json");
			
			if (!exists(manifest))
			{
				return null;
			}
			
			auto source = "originalSourceFile" in parseJSON(readText(manifest));
			
			return source !is null && source.type == JSONType.string && source.str.length ? source.str : null;
		}
		catch (Exception error)
		{
			stderr.writeln("The install manifest beside ", entryPath, " could not be read: ", error.msg);
			
			return null;
		}
	}
	
	private static string realPathOf(string path)
	{
		import core.stdc.stdlib : free;
		import core.sys.posix.stdlib : realpath;
		import std.string : fromStringz, toStringz;
		
		char* resolved = realpath(path.toStringz, null);
		
		if (resolved is null)
		{
			return path;
		}
		scope (exit)
		{
			free(resolved);
		}
		
		return resolved.fromStringz.idup;
	}
	
	/// Only an AppImage file the store can name exactly may go to the trash in place of an installer
	static bool isTrashable(string path)
	{
		return path.length && isAbsolute(path) && path.toLower.endsWith(".appimage") && exists(path) && isFile(path);
	}
}

unittest
{
	assert(Installed.keyOf("Frozen-Bubble") == Installed.keyOf("frozen bubble"));
	assert(Installed.keyOf("Årstider 2") == "årstider2");
	assert(Installed.keyOf("音乐") == "音乐");
	assert(Installed.keyOf("--").length == 0);
	
	assert(Installed.appImageRunBy(`"/home/a b/App.AppImage" %U`) == "/home/a b/App.AppImage");
	assert(Installed.appImageRunBy(`env FOO=1 /opt/app.appimage --flag`) == "/opt/app.appimage");
	assert(Installed.appImageRunBy(`/usr/bin/app %f`) is null);
	assert(Installed.appImageRunBy(`"unclosed`) is null);
}
