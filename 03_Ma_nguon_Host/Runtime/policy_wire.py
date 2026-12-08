"""Experimental two-outstanding-job transport, only for frame-window SOF.

Strict expected-ID FIFO response order; no purge, retry, sync search or golden
substitution. The FT245 bus still arbitrates its physical directions.
"""
import time
import numpy as np
import pipeline_host as ph
rt=ph.rt
class PolicyWire:
    def __init__(self,device,profiler,first_job_id=40_000_000,timeout=5.,policy=3):
        if type(policy) is not int or policy not in range(4):raise ValueError("Invalid policy")
        self.policy=policy
        self.device=device;self.profiler=profiler;self.first_job_id=first_job_id;self.timeout=timeout
        self.rows=[];self.received=[];self.inputs=[];self.operations=0;self.failed=False
        self.last_request=b'';self.last_response=bytearray();self.queue=[]
        self.wire=rt.host.FrameTransport(device,timeout=timeout,clock=time.perf_counter)
    def exchange(self,job):raise RuntimeError('Queued variant must use layer batch admission')
    def _send(self,job):
        if self.failed or len(self.queue)>=2:raise ValueError('Terminal failure or full Host window')
        jobid=self.first_job_id+len(self.rows)+len(self.queue)
        if job['op']!=len(self.rows)+len(self.queue)+1:raise ValueError('Unexpected operation order')
        with self.profiler.span('protocol_pack_metadata_and_conversion'):
            raw=rt.host.codec.build_request(jobid,self.policy,job['a'].tobytes(),job['b'].tobytes())
            rt.host.codec.parse_request_frame(raw,jobid,self.policy)
        deadline=time.perf_counter()+self.timeout;sent=0;started=time.perf_counter()
        while sent<len(raw):
            self.wire._io_timeout(deadline);accepted=self.device.write(raw[sent:])
            if type(accepted) is not int or not 0<=accepted<=len(raw)-sent:raise ValueError('Invalid write progress')
            sent+=accepted;self.wire._remaining(deadline)
            if not accepted:time.sleep(min(.001,self.wire._remaining(deadline)))
        self.queue.append(dict(job=job,id=jobid,deadline=deadline,request=raw,started=started))
    def _receive(self):
        item=self.queue[0];self.last_request=item['request'];self.last_response=bytearray();deadline=item['deadline']
        calls=dict(read_calls=0,write_calls=0,zero_progress_calls=0)
        header=self.wire._read_exact(16,deadline,self.last_response.extend,calls)
        version,command,jobid,status,length=rt.host.codec.RESPONSE_HEADER.unpack(header[2:])
        if header[:2]!=rt.host.codec.RESPONSE_SYNC or version!=2 or command!=0x82 or jobid!=item['id']:
            raise ValueError('Queued response header/expected JobID mismatch; no resync')
        if length!=(0 if status else rt.host.codec.RESPONSE_PAYLOAD_BYTES):raise ValueError('Queued length invalid')
        body=self.wire._read_exact(length+2,deadline,self.last_response.extend,calls)
        with self.profiler.span('protocol_pack_metadata_and_conversion'):
            response=rt.host.codec.parse_response_frame(header+body,item['id'],self.policy).require_success()
            job=item['job'];f=rt.host.features(job['a'],job['b']);m=response.metadata
            if response.actual_mode!=(rt.host.expected_mode(f) if self.policy==3 else self.policy) or not all(m[k]==v for k,v in f.items()):raise ValueError('Mode/features mismatch')
            if (m['raw_reads']!=8192 or m['prep_cycles']!=m['format_cycles']+1 or
                m['compute_cycles']!=m['prep_cycles']+m['kernel_cycles']+m['cpu_control_cycles']):raise ValueError('Cycle metadata mismatch')
            c=np.array(response.c_values,np.int32).reshape(64,64)
            self.rows.append(dict(job=len(self.rows),job_id=item['id'],op=job['op'],layer=job['layer'],head=job['head'],
                policy=self.policy,metadata=m,C_words=4096,C_mismatches=None,golden_checked=False,
                host_exchange_wall_seconds=time.perf_counter()-item['started'],
                exchange_times_overlap_do_not_sum=True,request_bytes=len(item['request']),response_bytes=len(header+body)))
            self.received.append(c.copy());self.inputs.append(job['a'].tobytes()+job['b'].tobytes());self.operations+=1
            self.queue.pop(0);return c
    def exchange_layer(self,jobs):
        if self.failed or self.queue or len(jobs)!=12:raise ValueError('Require fresh 12-head layer with empty queue')
        result=[];next_job=0
        try:
            while len(result)<12:
                while next_job<12 and len(self.queue)<2:self._send(jobs[next_job]);next_job+=1
                result.append(self._receive())
            if self.device.in_waiting!=0:raise ValueError('Trailing bytes after layer')
            return result
        except BaseException:self.failed=True;raise
