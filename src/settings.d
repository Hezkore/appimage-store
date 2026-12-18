module settings;

import std.file : exists, mkdirRecurse;
import std.path : buildPath, dirName;
import std.stdio : stderr;

import glib.global : getHomeDir, getUserConfigDir, getUserSpecialDir, getUserStateDir;
import glib.key_file : KeyFile;
import glib.types : KeyFileFlags, UserDirectory;

enum Style
{
	system,
	light,
	dark,
}

enum StartShelf
{
	newApps,
	allApps,
	last,
}

enum AfterDownload
{
	open,
	showInFolder,
	nothing,
}

enum CatalogCheck
{
	everyStart,
	hourly,
	daily,
}

struct WindowSize
{
	int width = 1100;
	int height = 760;
	bool isMaximized;
}

/// Read on every access, since a person may edit the file by hand
private struct IniFile
{
	string path;
	
	KeyFile load()
	{
		auto file = new KeyFile;
		
		if (exists(path))
		{
			// A file someone broke by hand counts as empty, and the next save writes it whole
			try
			{
				file.loadFromFile(path, KeyFileFlags.None);
			}
			catch (Exception error)
			{
				stderr.writeln("The broken file ", path, " counts as empty: ", error.msg);
				
				return new KeyFile;
			}
		}
		
		return file;
	}
	
	void save(KeyFile file)
	{
		mkdirRecurse(dirName(path));
		file.saveToFile(path);
	}
	
	string text(string group, string key)
	{
		try
		{
			return load().getString(group, key);
		}
		catch (Exception)
		{
			return null;
		}
	}
	
	void setText(string group, string key, string value)
	{
		auto file = load();
		
		file.setString(group, key, value);
		save(file);
	}
	
	void removeKey(string group, string key)
	{
		import std.algorithm : canFind;
		
		auto file = load();
		
		if (file.hasGroup(group) && file.getKeys(group).canFind(key))
		{
			file.removeKey(group, key);
			save(file);
		}
	}
}

final class Settings
{
	/// Ordinary users should only meet apps they can install
	enum bool hidesIncompatibleByDefault = true;
	enum bool hidesWithoutDownloadByDefault = true;
	
	private static IniFile ini()
	{
		return IniFile(buildPath(getUserConfigDir(), "appimage-store", "settings.ini"));
	}
	
	static WindowSize windowSize()
	{
		WindowSize size;
		auto file = ini.load();
		
		if (file.hasGroup("Window"))
		{
			size.width = file.getInteger("Window", "width");
			size.height = file.getInteger("Window", "height");
			size.isMaximized = file.getBoolean("Window", "maximized");
		}
		
		return size;
	}
	
	static void setWindowSize(WindowSize size)
	{
		auto file = ini.load();
		
		file.setInteger("Window", "width", size.width);
		file.setInteger("Window", "height", size.height);
		file.setBoolean("Window", "maximized", size.isMaximized);
		ini.save(file);
	}
	
	static T value(T)(string group, string key, T fallback)
	{
		import std.conv : to;
		
		string stored = ini.text(group, key);
		
		if (!stored.length)
		{
			return fallback;
		}
		try
		{
			return stored.to!T;
		}
		catch (Exception)
		{
			return fallback;
		}
	}
	
	static void setValue(T)(string group, string key, T value)
	{
		import std.conv : to;
		
		ini.setText(group, key, value.to!string);
	}
	
	static string downloadFolder()
	{
		string chosen = ini.text("Downloads", "folder");
		
		if (chosen.length)
		{
			return chosen;
		}
		
		string downloads = getUserSpecialDir(UserDirectory.DirectoryDownload);
		
		return downloads.length ? downloads : buildPath(getHomeDir(), "Downloads");
	}
	
	static void setDownloadFolder(string folder)
	{
		ini.setText("Downloads", "folder", folder);
	}
}

final class Downloads
{
	private enum group = "Files";
	
	private static IniFile ini()
	{
		return IniFile(buildPath(getUserStateDir(), "appimage-store", "downloads.ini"));
	}
	
	static string fileOf(string appId)
	{
		return ini.text(group, appId);
	}
	
	static void remember(string appId, string path)
	{
		ini.setText(group, appId, path);
	}
}

/// Kept for a day, for the app's page to give the reason before anyone asks
final class Misses
{
	private enum group = "Missing";
	
	private static IniFile ini()
	{
		return IniFile(buildPath(getUserStateDir(), "appimage-store", "lookups.ini"));
	}
	
	static string reasonKeyOf(string appId)
	{
		import core.time : days;
		import std.conv : to;
		import std.datetime.systime : Clock, SysTime;
		import std.string : indexOf;
		
		string entry = ini.text(group, appId);
		auto space = entry.indexOf(' ');
		
		if (space < 1)
		{
			return null;
		}
		try
		{
			auto lookedAt = SysTime.fromUnixTime(entry[0 .. space].to!long);
			
			return Clock.currTime - lookedAt < 1.days ? entry[space + 1 .. $] : null;
		}
		catch (Exception)
		{
			return null;
		}
	}
	
	static void remember(string appId, string reasonKey)
	{
		import std.conv : to;
		import std.datetime.systime : Clock;
		
		ini.setText(group, appId, Clock.currTime.toUnixTime.to!string ~ " " ~ reasonKey);
	}
	
	static void forget(string appId)
	{
		ini.removeKey(group, appId);
	}
}
