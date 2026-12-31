using System; using System.Collections.Concurrent; using System.Collections.Generic; using System.IO; using System.Net; using System.Net.Sockets; using System.Text; using System.Threading;
public class RawRequest { public string Head; public byte[] Body; public int Conn; public double BodyDelayMs; }
public class RawServer {
  TcpListener l; public int Port; public ConcurrentQueue<RawRequest> Requests = new ConcurrentQueue<RawRequest>();
  public ConcurrentDictionary<string, byte[]> Routes = new ConcurrentDictionary<string, byte[]>();
  public bool Send100 = true; public string DropRoute = "/drop"; int conns = 0; public byte[] RawReply = null;
  public RawServer() { l = new TcpListener(IPAddress.Loopback, 0); l.Start(200); Port = ((IPEndPoint)l.LocalEndpoint).Port; var t = new Thread(Loop); t.IsBackground = true; t.Start(); }
  void Loop() { while (true) { TcpClient c; try { c = l.AcceptTcpClient(); } catch { return; } int id = Interlocked.Increment(ref conns); var t = new Thread(delegate() { Handle(c, id); }); t.IsBackground = true; t.Start(); } }
  public void Route(string path, string head, byte[] body) { Route(path, head, body, true, body == null ? 0 : body.Length); }
  public void Route(string path, string head, byte[] body, bool addLength, long len) {
    var h = Encoding.UTF8.GetBytes(head.TrimEnd('\r','\n') + "\r\n" + (addLength ? "Content-Length: " + len + "\r\n" : "") + "\r\n");
    var all = new byte[h.Length + (body == null ? 0 : body.Length)]; Buffer.BlockCopy(h, 0, all, 0, h.Length); if (body != null) Buffer.BlockCopy(body, 0, all, h.Length, body.Length); Routes[path] = all; }
  void Handle(TcpClient c, int id) { try { using (c) { var s = c.GetStream();
    if (RawReply != null) { var tmp = new byte[65536]; s.Read(tmp, 0, tmp.Length); s.Write(RawReply, 0, RawReply.Length); Thread.Sleep(100); return; }
    while (true) { var sb = new StringBuilder(); int b; while ((b = s.ReadByte()) >= 0) { sb.Append((char)b); if (b == 10 && sb.Length > 3 && sb[sb.Length-2]=='\r' && sb[sb.Length-3]=='\n') break; }
      if (sb.Length == 0) return; var head = sb.ToString(); var sw = System.Diagnostics.Stopwatch.StartNew(); int len = 0; foreach (var line in head.Split('\n')) if (line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase)) len = int.Parse(line.Substring(15).Trim());
      if (Send100 && head.IndexOf("100-continue", StringComparison.OrdinalIgnoreCase) >= 0) { var x = Encoding.ASCII.GetBytes("HTTP/1.1 100 Continue\r\n\r\n"); s.Write(x, 0, x.Length); }
      var body = new byte[len]; int r = 0; while (r < len) { int n = s.Read(body, r, len - r); if (n <= 0) break; r += n; }
      Requests.Enqueue(new RawRequest { Head = head, Body = body, Conn = id, BodyDelayMs = sw.Elapsed.TotalMilliseconds });
      var path = head.Split(' ')[1].Split('?')[0]; if (path == DropRoute) return;
      byte[] o; if (!Routes.TryGetValue(path, out o)) o = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\n\r\n{\"ok\":true}");
      s.Write(o, 0, o.Length); s.Flush(); if (Encoding.ASCII.GetString(o, 0, Math.Min(o.Length, 2000)).IndexOf("Connection: close") >= 0) return; } } } catch (IOException) {} catch (SocketException) {} catch (ObjectDisposedException) {} }
}
