module project;

final class Project
{
	enum string appName = valueOf("app_name");
	
	private static string valueOf(string key)
	{
		import std.algorithm : startsWith;
		import std.string : splitLines, strip;
		
		foreach (line; import("project.conf").splitLines)
		{
			if (line.startsWith(key ~ "="))
			{
				return line[key.length + 1 .. $].strip(`"`);
			}
		}
		assert(false, "project.conf has no " ~ key);
	}
}
