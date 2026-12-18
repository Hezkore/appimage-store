module host;

import std.algorithm : map;
import std.array : array, split;
import std.conv : ConvException, to;
import std.string : fromStringz;

import catalog.app : CatalogApp;

final class Host
{
	private static string glibcVersion;
	
	static string glibc()
	{
		pragma(mangle, "gnu_get_libc_version") extern (C) static const(char)* gnu_get_libc_version() nothrow @nogc;
		
		if (glibcVersion is null)
		{
			glibcVersion = gnu_get_libc_version().fromStringz.idup;
		}
		
		return glibcVersion;
	}
	
	static bool canRun(const ref CatalogApp app)
	{
		return compareVersions(app.glibcRequired, glibc()) <= 0;
	}
	
	/// A version that is no number compares as equal, and never warns
	static int compareVersions(string first, string second)
	{
		int[] firstParts;
		int[] secondParts;
		
		try
		{
			firstParts = first.split(".").map!(part => part.to!int).array;
			secondParts = second.split(".").map!(part => part.to!int).array;
		}
		catch (ConvException)
		{
			return 0;
		}
		foreach (i; 0 .. firstParts.length > secondParts.length ? firstParts.length : secondParts.length)
		{
			int firstPart = i < firstParts.length ? firstParts[i] : 0;
			int secondPart = i < secondParts.length ? secondParts[i] : 0;
			
			if (firstPart != secondPart)
			{
				return firstPart < secondPart ? -1 : 1;
			}
		}
		
		return 0;
	}
}
