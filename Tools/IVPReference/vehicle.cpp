#include "PADIVP.h"
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <cstring>
static PADIVPSurface *box(float a,float b,float c){
    PADIVPVector points[8];int n=8;
    for(int i=0;i<8;i++)points[i]={(i&1)?a:-a,(i&2)?b:-b,(i&4)?c:-c};
    return PADIVPBuild(points,8,&n,1);
}
static void check(int r){if(!r) std::abort();}
int main(){
    puts("case,step,px,py,pz,vx,vy,vz,wx,wy,wz,Fz,omega,angle,compression,rpm,gear");
    for(int pass=0;pass<6;++pass){
        auto *s=PADIVPCreate({0,0,-800},.015f);
        PADIVPBody b{};b.mass=900;b.inertia={500,210,625};b.pose.rotation.w=1;
        b.gravity=b.collision=1;b.pose.origin.z=pass==5?96:32;
        if(pass==4) check(PADIVPSetSurface(s,1,0,.15f,.5f));
        auto *shape=box(28,58,6),*world=box(4000,4000,8);
        auto ground=b;ground.immovable=1;ground.pose.origin.z=-8;
        check(PADIVPAdd(s,0,world,&ground));check(PADIVPAdd(s,1,shape,&b));
        PADIVPVehicle v{};
        v.front={{-26,42,-4},{26,42,-4},13,13,56,5,6,12,1,.5};
        v.rear=v.front;v.rear.left.y=v.rear.right.y=-42;
        v.horsepower=300;v.gearRatio=3.1;v.axleRatio=3.7;v.maxRPM=5500;v.maxSteerDegrees=32;
        v.secondGear=2;v.thirdGear=1.35;v.fourthGear=.92;v.shiftUpRPM=3400;v.shiftDownRPM=1200;
        if(pass==1) v.addGravity=.5f;
        check(PADIVPAttachVehicle(s,1,&v));
        for(int j=0;j<290;++j){
            PADIVPPose x{}; PADIVPWheel w[4]{}; int gear=0;float rpm=0;
            float throttle=j>=100&&j<160?(pass==3?-1.f:1.f):0;
            check(PADIVPDrive(s,1,throttle,pass==2&&j>=120&&j<160?.3f:0,j>=160?1:0,j>=160));
            check(PADIVPAdvance(s,&x,1));check(PADIVPReadWheels(s,1,w,4));check(PADIVPReadEngine(s,1,&gear,&rpm));
            printf("%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d\n",pass,j+1,x.origin.x,x.origin.y,x.origin.z,x.velocity.x,x.velocity.y,x.velocity.z,x.spin.x,x.spin.y,x.spin.z,w[0].normalForce+w[1].normalForce+w[2].normalForce+w[3].normalForce,w[0].angularSpeed,w[0].rotation,w[0].compression,rpm,gear);
        }
        PADIVPDestroy(s);PADIVPFreeSurface(shape);PADIVPFreeSurface(world);
    }
}
