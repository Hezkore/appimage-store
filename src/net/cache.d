module net.cache;

import core.time : Duration, days;
import std.algorithm : clamp, sort;
import std.datetime.systime : Clock, SysTime;
import std.file : DirEntry, dirEntries, exists, remove, setTimes, SpanMode, timeLastModified;
import std.path : buildPath;
import std.stdio : stderr;

import glib.global : getUserCacheDir;

import settings : Settings;

struct CacheSize
{
	ulong bytes;
	size_t files;
}

alias SizeHandler = void delegate(CacheSize size);

final class Cache
{
	enum ulong megabyte = 1024 * 1024;
	enum int defaultLimitMegabytes = 500;
	enum int defaultKeepDays = 30;
	/// A hand-edited value outside these bounds would empty the cache on every write
	private enum int smallestLimitMegabytes = 50;
	private enum int fewestKeepDays = 1;
	
	/// Set once before any thread starts, and read by the cleanup threads
	private __gshared string root;
	/// Two cleanups at once could remove the same files
	private __gshared Object folderLock;
	private static ulong limit;
	private static ulong writtenSinceTrim;
	
	shared static this()
	{
		root = buildPath(getUserCacheDir(), "appimage-store");
		folderLock = new Object;
	}
	
	static string folder()
	{
		return root;
	}
	
	static int limitMegabytes()
	{
		return Settings.value("Cache", "limitMegabytes", defaultLimitMegabytes).clamp(smallestLimitMegabytes, int.max);
	}
	
	static int keepDays()
	{
		return Settings.value("Cache", "keepDays", defaultKeepDays).clamp(fewestKeepDays, int.max);
	}
	
	/// Keeps the change time, which tells how fresh the copy is
	static void markUsed(string path)
	{
		try
		{
			setTimes(path, Clock.currTime, timeLastModified(path));
		}
		catch (Exception error)
		{
			stderr.writeln("A cache file was not marked as used: ", error.msg);
		}
	}
	
	static void noteWritten(size_t bytes)
	{
		writtenSinceTrim += bytes;
		if (limit && writtenSinceTrim > limit / 10)
		{
			trim(null);
		}
	}
	
	static void trim(void delegate() onDone)
	{
		ulong limitNow = limit = limitMegabytes() * megabyte;
		Duration keep = keepDays().days;
		string folderNow = root;
		
		writtenSinceTrim = 0;
		runInBackground(() {
			auto entries = files(folderNow);
			SysTime oldest = Clock.currTime - keep;
			ulong total;
			
			entries.sort!((a, b) => a.timeLastAccessed > b.timeLastAccessed);
			foreach (entry; entries)
			{
				total += entry.size;
				if (entry.timeLastAccessed < oldest || total > limitNow)
				{
					removeFile(entry.name);
				}
			}
		}, onDone);
	}
	
	static void measure(SizeHandler onSize)
	{
		string folderNow = root;
		CacheSize size;
		
		runInBackground(() {
			foreach (entry; files(folderNow))
			{
				size.bytes += entry.size;
				size.files++;
			}
		}, () { onSize(size); });
	}
	
	static void clear(void delegate() onDone)
	{
		string folderNow = root;
		
		writtenSinceTrim = 0;
		runInBackground(() {
			foreach (entry; files(folderNow))
			{
				removeFile(entry.name);
			}
		}, onDone);
	}
	
	private static void runInBackground(void delegate() work, void delegate() onDone)
	{
		import core.thread : Thread;
		import glib.global : idleAdd;
		import glib.types : PRIORITY_DEFAULT;
		
		new Thread({
			synchronized (folderLock)
			{
				try
				{
					work();
				}
				catch (Exception error)
				{
					stderr.writeln("The cache folder could not be cleaned: ", error.msg);
				}
			}
			if (onDone !is null)
			{
				idleAdd(PRIORITY_DEFAULT, () {
					onDone();
					
					return false;
				});
			}
		}).start();
	}
	
	private static DirEntry[] files(string folder)
	{
		DirEntry[] entries;
		
		if (!exists(folder))
		{
			return entries;
		}
		foreach (string name; dirEntries(folder, SpanMode.shallow))
		{
			try
			{
				auto entry = DirEntry(name);
				
				if (entry.isFile)
				{
					entries ~= entry;
				}
			}
			catch (Exception)
			{
				continue;
			}
		}
		
		return entries;
	}
	
	private static void removeFile(string name)
	{
		try
		{
			remove(name);
		}
		catch (Exception error)
		{
			stderr.writeln("A cache file could not be removed: ", error.msg);
		}
	}
}
