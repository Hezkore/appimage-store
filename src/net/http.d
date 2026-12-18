module net.http;

import core.time : Duration;
import std.conv : to;
import std.datetime.systime : Clock;
import std.digest : toHexString, LetterCase;
import std.digest.sha : sha1Of;
import std.file : exists, mkdirRecurse, read, remove, rename, setTimes, timeLastModified, write;
import std.parallelism : task, TaskPool;
import std.path : buildPath;
import std.stdio : File, stderr;

import gio.async_result : AsyncResult;
import gio.cancellable : Cancellable;
import gio.input_stream : InputStream;
import glib.bytes : Bytes;
import glib.global : idleAdd;
import glib.types : PRIORITY_DEFAULT, PRIORITY_LOW;
import gobject.object : ObjectWrap;
import soup.message : Message;
import soup.session : Session;
import soup.types : Status;

import lang : Lang;
import net.cache : Cache;

alias BytesHandler = void delegate(ubyte[] data);
alias ErrorHandler = void delegate(string message);
alias TextHandler = void delegate(string text);
alias ProgressHandler = void delegate(ulong received, ulong total);

/// Keeps the wrapper alive until the copy is made, since its finalizer frees the data
ubyte[] dataOf(Bytes bytes)
{
	scope (exit)
	{
		destroy(bytes);
	}
	
	return bytes.getData();
}

private struct CachedCopy
{
	ubyte[] data;
	string etag;
	Duration age;
}

final class Http
{
	private enum userAgent = "appimage-store";
	private enum uint timeoutSeconds = 30;
	private enum uint idleTimeoutSeconds = 60;
	
	private static Session session;
	private static string cacheDir;
	/// A download that winds down must never touch the partial file of the next one
	private static uint downloadCount;
	private static TaskPool diskReader;
	
	static void start()
	{
		diskReader = new TaskPool(1);
		diskReader.isDaemon = true;
		useSystemCertificates();
		session = new Session;
		session.setUserAgent(userAgent);
		session.setTimeout(timeoutSeconds);
		session.setIdleTimeout(idleTimeoutSeconds);
		cacheDir = Cache.folder();
		try
		{
			mkdirRecurse(cacheDir);
			Cache.trim(null);
		}
		catch (Exception error)
		{
			stderr.writeln("The cache folder is not usable: ", error.msg);
		}
	}
	
	/// The TLS backend looks for certificates only where its build system keeps them
	private static void useSystemCertificates()
	{
		import std.string : toStringz;
		import std.typecons : Yes;
		import gio.c.functions : g_tls_file_database_new;
		import gio.tls_backend : TlsBackend;
		import gio.tls_database : TlsDatabase;
		import glib.c.types : GError;
		import glib.error : ErrorWrap;
		
		static immutable bundles = [
			"/etc/ssl/certs/ca-certificates.crt",
			"/etc/pki/tls/certs/ca-bundle.crt",
			"/etc/ssl/ca-bundle.pem",
			"/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem",
			"/etc/pki/tls/cacert.pem",
			"/etc/ssl/cert.pem",
		];
		
		foreach (bundle; bundles)
		{
			if (!exists(bundle))
			{
				continue;
			}
			
			GError* error;
			auto database = g_tls_file_database_new(bundle.toStringz, &error);
			
			if (error !is null)
			{
				stderr.writeln("The certificates in ", bundle, " did not load: ", new ErrorWrap(error, Yes.Take).msg);
				continue;
			}
			TlsBackend.getDefault().setDefaultDatabase(ObjectWrap._getDObject!TlsDatabase(database, Yes.Take));
			
			return;
		}
	}
	
	static void fetch(string url, Duration freshFor, BytesHandler onBytes, ErrorHandler onError)
	{
		string path = cachePath(url);
		
		readCache(path, (CachedCopy copy) {
			if (copy.data !is null)
			{
				onBytes(copy.data);
				if (copy.age < freshFor)
				{
					return;
				}
			}
			
			auto message = new Message("GET", url);
			
			if (copy.etag.length)
			{
				message.getRequestHeaders().replace("If-None-Match", copy.etag);
			}
			send(message, copy.data !is null ? PRIORITY_LOW : PRIORITY_DEFAULT, (ubyte[] data) {
				if (message.getStatus() == Status.NotModified)
				{
					touch(path);
					touch(path ~ ".etag");
					
					return;
				}
				writeCache(path, data, message.getResponseHeaders().getOne("ETag"));
				onBytes(data);
			}, onError);
		});
	}
	
	/// A newer copy from the web waits in the cache for the next time
	static void fetchFirst(string url, Duration freshFor, BytesHandler onBytes, ErrorHandler onError)
	{
		bool isDelivered;
		
		fetch(url, freshFor, (ubyte[] data) {
			if (!isDelivered)
			{
				isDelivered = true;
				onBytes(data);
			}
		}, (string error) {
			if (!isDelivered)
			{
				onError(error);
			}
		});
	}
	
	static void get(string url, BytesHandler onBytes, ErrorHandler onError)
	{
		send(new Message("GET", url), PRIORITY_DEFAULT, onBytes, onError);
	}
	
	static void resolve(string url, TextHandler onAddress, ErrorHandler onError)
	{
		auto message = new Message("HEAD", url);
		
		send(message, PRIORITY_DEFAULT, (ubyte[] data) { onAddress(message.getUri().toString_()); }, onError);
	}
	
	static void download(string url, string path, ProgressHandler onProgress, TextHandler onSaved, ErrorHandler onError,
		Cancellable cancellable)
	{
		auto message = new Message("GET", url);
		
		// A compressed body would not match the length the server gives
		message.getRequestHeaders().replace("Accept-Encoding", "identity");
		session.sendAsync(message, PRIORITY_DEFAULT, cancellable, (ObjectWrap source, AsyncResult result) {
			try
			{
				auto stream = session.sendFinish(result);
				
				if (!isSuccess(message.getStatus()))
				{
					onError(statusText(message));
					
					return;
				}
				
				long length = message.getResponseHeaders().getContentLength();
				string partPath = path ~ "." ~ (++downloadCount).to!string ~ ".part";
				auto transfer = new Transfer(stream, path, partPath, length > 0 ? length : 0, cancellable);
				
				transfer.onProgress = onProgress;
				transfer.onSaved = onSaved;
				transfer.onError = onError;
				transfer.readNext();
			}
			catch (Exception error)
			{
				onError(error.msg);
			}
		});
	}
	
	private static void send(Message message, int priority, BytesHandler onBytes, ErrorHandler onError)
	{
		session.sendAndReadAsync(message, priority, null, (ObjectWrap source, AsyncResult result) {
			ubyte[] data;
			
			try
			{
				data = dataOf(session.sendAndReadFinish(result));
			}
			catch (Exception error)
			{
				onError(error.msg);
				
				return;
			}
			
			auto status = message.getStatus();
			
			if (!isSuccess(status) && status != Status.NotModified)
			{
				onError(statusText(message));
				
				return;
			}
			onBytes(data);
		});
	}
	
	private static bool isSuccess(Status status)
	{
		return status >= 200 && status < 300;
	}
	
	private static string statusText(Message message)
	{
		import std.datetime.systime : SysTime;
		import std.format : format;
		
		auto headers = message.getResponseHeaders();
		string reset = headers.getOne("X-RateLimit-Reset");
		
		if (headers.getOne("X-RateLimit-Remaining") == "0" && reset.length)
		{
			try
			{
				auto time = SysTime.fromUnixTime(reset.to!long);
				
				return Lang.text("http.rate_limit", message.getUri().getHost(), headers.getOne("X-RateLimit-Limit"),
					format("%02d:%02d", time.hour, time.minute));
			}
			catch (Exception)
			{
				stderr.writeln("The rate limit gives an unreadable reset time: ", reset);
			}
		}
		
		return Lang.text("http.status", cast(int) message.getStatus(), message.getReasonPhrase());
	}
	
	private static string cachePath(string url)
	{
		return buildPath(cacheDir, toHexString!(LetterCase.lower)(sha1Of(url)).idup);
	}
	
	private static void readCache(string path, void delegate(CachedCopy copy) onCopy)
	{
		diskReader.put(task({
			CachedCopy copy = readCopy(path);
			
			idleAdd(PRIORITY_DEFAULT, () {
				onCopy(copy);
				
				return false;
			});
		}));
	}
	
	private static CachedCopy readCopy(string path)
	{
		CachedCopy copy;
		
		try
		{
			if (!exists(path))
			{
				return copy;
			}
			copy.age = Clock.currTime - timeLastModified(path);
			copy.data = cast(ubyte[]) read(path);
			
			string etagPath = path ~ ".etag";
			
			copy.etag = exists(etagPath) ? cast(string) read(etagPath) : null;
			Cache.markUsed(path);
		}
		catch (Exception error)
		{
			stderr.writeln("A cache file could not be read: ", error.msg);
			copy = CachedCopy.init;
		}
		
		return copy;
	}
	
	/// A full disk must never leave half a copy behind
	private static void writeCache(string path, ubyte[] data, string etag)
	{
		string partPath = path ~ ".part";
		
		try
		{
			write(partPath, data);
			rename(partPath, path);
			if (etag.length)
			{
				write(path ~ ".etag", etag);
			}
			else if (exists(path ~ ".etag"))
			{
				remove(path ~ ".etag");
			}
			Cache.noteWritten(data.length);
		}
		catch (Exception error)
		{
			stderr.writeln("A cache file could not be written: ", error.msg);
		}
	}
	
	private static void touch(string path)
	{
		auto now = Clock.currTime;
		
		try
		{
			if (exists(path))
			{
				setTimes(path, now, now);
			}
		}
		catch (Exception error)
		{
			stderr.writeln("A cache file could not be touched: ", error.msg);
		}
	}
	
	private static final class Transfer
	{
		private enum size_t chunkSize = 256 * 1024;
		
		ProgressHandler onProgress;
		TextHandler onSaved;
		ErrorHandler onError;
		
		private InputStream stream;
		private string path;
		private string partPath;
		private File file;
		private ulong total;
		private ulong received;
		private Cancellable cancellable;
		
		this(InputStream stream, string path, string partPath, ulong total, Cancellable cancellable)
		{
			this.stream = stream;
			this.path = path;
			this.partPath = partPath;
			this.total = total;
			this.cancellable = cancellable;
			file = File(partPath, "wb");
		}
		
		void readNext()
		{
			stream.readBytesAsync(chunkSize, PRIORITY_DEFAULT, cancellable, &onChunk);
		}
		
		private void onChunk(ObjectWrap source, AsyncResult result)
		{
			ubyte[] chunk;
			
			try
			{
				chunk = dataOf(stream.readBytesFinish(result));
				file.rawWrite(chunk);
			}
			catch (Exception error)
			{
				fail(error.msg);
				
				return;
			}
			if (chunk.length == 0)
			{
				finish();
				
				return;
			}
			received += chunk.length;
			onProgress(received, total);
			readNext();
		}
		
		private void finish()
		{
			string savedPath;
			
			if (total > 0 && received != total)
			{
				fail(Lang.text("http.connection_ended"));
				
				return;
			}
			try
			{
				file.close();
				savedPath = moveToFreeName(partPath, path);
			}
			catch (Exception error)
			{
				fail(error.msg);
				
				return;
			}
			onSaved(savedPath);
		}
		
		private void fail(string message)
		{
			try
			{
				file.close();
				if (exists(partPath))
				{
					remove(partPath);
				}
			}
			catch (Exception error)
			{
				stderr.writeln("A partial download could not be removed: ", error.msg);
			}
			onError(message);
		}
	}
	
	private static string moveToFreeName(string file, string path)
	{
		import core.stdc.errno : EEXIST, errno;
		import core.sys.posix.fcntl : AT_FDCWD;
		import std.exception : ErrnoException;
		import std.format : format;
		import std.path : extension, stripExtension;
		import std.string : toStringz;
		
		enum uint renameNoReplace = 1;
		string name = path;
		
		for (uint number = 2; renameat2(AT_FDCWD, file.toStringz, AT_FDCWD, name.toStringz, renameNoReplace) != 0; number++)
		{
			if (errno != EEXIST)
			{
				throw new ErrnoException(name);
			}
			name = format("%s (%d)%s", path.stripExtension, number, path.extension);
		}
		
		return name;
	}
}

private extern (C) int renameat2(int oldDirectory, const(char)* oldPath, int newDirectory, const(char)* newPath,
	uint flags) nothrow @nogc;
